#+build !amd64
package testing

has_avx2 :: proc() -> bool {
	return false
}
