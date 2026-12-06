// Tests that fail on purpose, run only by `aasm test --failing-suite`: the
// runner's own test runs them in a child and checks what it reports. Each
// takes a failure path that no passing run of the other tests can.
package testing

add_failing_tests :: proc(suite: ^Suite) {
	add(suite, "failing.two-failures", failing_twice)
	add(suite, "failing.build-folder", failing_build_folder)
	add(suite, "failing.no-dynamic-code", failing_native_call)
}

@(private = "file")
failing_twice :: proc(t: ^T) {
	fail(t, "the first failure\nits second line")
	fail(t, "the second failure")
}

// Run in a repository where "build" is a file.
@(private = "file")
failing_build_folder :: proc(t: ^T) {
	build_folder(t, "never")
}

// Code that returns, in a process that may not make memory executable.
@(private = "file")
failing_native_call :: proc(t: ^T) {
	if !expect(t, forbid_dynamic_code(), "this system cannot forbid dynamic code") { return }
	_, called := call_returning_u32({0xC3})
	expect(t, called, "the fixture could not be loaded")
}
