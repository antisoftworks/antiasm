// The syntax tree of docs/language.md, grammar v0, as the parser builds it.
// Each declaration, line, operand, attribute, clause, field, import entry,
// name, type, literal, expression and factor keeps the span of its bytes in
// the source; a parameter, local, bind, region or align item is reported at
// its name, a term at its expression. The tree holds what was written, in the
// order written: names stay names (nothing is resolved), literals keep their
// spelling, and attributes and clauses keep their source order. A declaration
// with a syntax error is left out of the tree: later stages see only
// declarations that parsed (docs/diagnostics.md, Order).
package syntax

// A name as written: an identifier, or a label with its dot.
Name :: struct {
	text: string,
	span: Span,
}

// A string literal: the bytes it stands for, its escapes undone.
String_Literal :: struct {
	value: string,
	span:  Span,
}

File :: struct {
	module: Name,
	uses:   []Use,
	decls:  []Decl,
}

Use :: struct {
	name: Name,
	path: String_Literal,
	span: Span,
}

// A top-level declaration. The span is the whole of it, its name (or `import`)
// up to its last token.
Decl :: struct {
	name: Name,
	span: Span,
	kind: Decl_Kind,
}

Decl_Kind :: union {
	Constant,
	Data,
	Layout,
	Import,
	Function,
}

Constant :: struct {
	type:  Name,
	value: Expr,
}

Data :: struct {
	writable: bool, // `data`; `rodata` when false
	align:    Maybe(Expr),
	value:    Data_Value,
}

Data_Value :: union {
	String_Literal,
	Data_Scalar,
	Data_Array,
	Data_Zero,
}

Data_Scalar :: struct {
	type:  Name,
	value: Expr,
}

Data_Array :: struct {
	type:   Name,
	values: []Expr,
}

// That many zero bytes.
Data_Zero :: struct {
	count: Expr,
}

Layout :: struct {
	size, align: Expr,
	fields:      []Field,
}

Field :: struct {
	name:   Name,
	type:   Mem_Type,
	offset: Expr,
	span:   Span,
}

// A type of memory: `[count]` for each array level, outermost first, then the
// element, a scalar type or a layout's name. A register type is one with no
// counts.
Mem_Type :: struct {
	counts:  []Expr,
	element: Name,
	span:    Span,
}

Import :: struct {
	library:   String_Literal,
	functions: []Import_Fn,
}

Import_Fn :: struct {
	name:       Name,
	convention: String_Literal,
	params:     []Param,
	result:     Maybe(Name),
	span:       Span,
}

Param :: struct {
	name, type: Name,
}

Function :: struct {
	convention: Maybe(String_Literal),
	params:     []Param,
	results:    []Param,
	header:     Span, // the name up to the end of the results
	attributes: []Attribute, // in source order
	opening:    Span, // `---`, or the locals and `{`
	locals:     Maybe([]Local), // written as [ ]
	body:       Maybe([]Body_Line), // none for a function written with ---
}

Local :: struct {
	name: Name,
	slot: bool, // `slot T`: stack memory, not a register
	type: Mem_Type,
}

Body_Line :: union {
	Label_Line,
	Instruction,
	Call,
	L0_Block,
}

Label_Line :: struct {
	label: Name, // with its dot
	span:  Span,
}

// A mnemonic with its suffixes (`add.wrap`, `mov.u32`) and its operands.
Instruction :: struct {
	mnemonic: Name,
	suffixes: []Name,
	operands: []Operand,
	span:     Span,
}

Call :: struct {
	dests:    []Name,
	grouped:  bool, // the destinations are written in ( )
	callee:   Qualified,
	args:     []Operand,
	span:     Span,
}

// A name, or two joined by a dot: `module.function`, `library.Function`,
// `Layout.field`, `ymm.hi`.
Qualified :: struct {
	first:  Name,
	second: Maybe(Name),
}

L0_Block :: struct {
	target:  Name,
	clauses: []Clause, // in source order
	lines:   []Body_Line, // labels and instructions only
	header:  Span, // the target up to the {
}

Clause_Kind :: enum u8 {
	In,
	Out,
	Scratch,
	Clobber,
}

Clause :: struct {
	kind:     Clause_Kind,
	binds:    []Bind, // in, out, scratch
	clobbers: []Qualified, // clobber
	span:     Span,
}

// A virtual register in a clause, pinned to a physical one when written
// `name = reg`.
Bind :: struct {
	name: Name,
	pin:  Maybe(Name),
}

Operand :: union {
	Expr,
	Memory,
	Address,
	Nil,
	Name, // a label
}

Memory :: struct {
	address: Expr,
	span:    Span,
}

// `&name`.
Address :: struct {
	name: Name,
	span: Span,
}

Nil :: struct {
	span: Span,
}

Attribute_Kind :: enum u8 {
	Entry,
	Export,
	Reads,
	Writes,
	Align,
	Cpu,
	Fp,
	Clobber,
}

Attribute :: struct {
	kind:     Attribute_Kind,
	span:     Span,
	symbol:   Maybe(String_Literal), // #export
	word:     Maybe(Name), // #reads and #writes: none or any; #fp: its mode
	regions:  []Region, // #reads, #writes
	aligns:   []Align_Item, // #align
	features: []Name, // #cpu
	clobbers: []Qualified, // #clobber
}

// A ptr parameter or a data declaration, and, when written, the bytes of it
// from `from` up to `to`.
Region :: struct {
	name:  Name,
	range: Maybe([2]Expr),
}

Align_Item :: struct {
	name:  Name,
	value: Expr,
}

// An expression, as the grammar writes it: terms joined by + and -, each a
// product of factors.
Expr :: struct {
	terms: []Term,
	span:  Span,
}

Term :: struct {
	minus:   bool, // subtracted; never the first term
	factors: []Factor,
}

Factor_Kind :: enum u8 {
	Int,
	Float,
	Name, // a name, or Layout.field and the like
	Len,
	Size_Of,
	Align_Of,
	Group, // ( expr )
}

Factor :: struct {
	kind:     Factor_Kind,
	negative: bool, // a unary minus is written before it
	text:     string, // a literal as written
	name:     Qualified, // Name; the argument of Len, Size_Of and Align_Of
	group:    ^Expr,
	span:     Span,
}
