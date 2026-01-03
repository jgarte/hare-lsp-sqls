// Sample file for testing import symbol resolution
use fmt;
use math::random;

// Function that uses imported modules.
export fn test_imports() void = {
	fmt::println("Testing imports")!;
	const r = random::init(12345);
	fmt::printfln("Random seed initialized: {}", r.state[0])!;
};
