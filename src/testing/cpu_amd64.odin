package testing

import "core:sys/info"

has_avx2 :: proc() -> bool {
	return .avx2 in info.cpu_features()
}
