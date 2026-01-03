// Sample file for testing tuple unpacking symbol resolution
use fmt;

// Returns a tuple of (x, y) coordinates.
fn get_coords() (int, int) = {
	return (10, 20);
};

// Test tuple unpacking binding.
export fn test_tuple_unpack() void = {
	// Basic tuple unpacking
	let (x, y) = get_coords();
	fmt::printfln("x={}, y={}", x, y)!;

	// Tuple unpacking with underscore (ignored value)
	let (a, _) = get_coords();
	fmt::printfln("a={}", a)!;

	// Use the unpacked values in expressions
	const sum = x + y;
	fmt::printfln("sum={}", sum)!;
};

// Test tuple unpacking with type annotation.
export fn test_tuple_unpack_typed() void = {
	let (first, second): (int, int) = (100, 200);
	fmt::printfln("first={}, second={}", first, second)!;
};
