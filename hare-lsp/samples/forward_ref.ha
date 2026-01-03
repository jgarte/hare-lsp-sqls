// Sample file for testing forward reference resolution.
use fmt;

// main calls helper which is declared AFTER main.
export fn main() void = {
	const result = helper(42);
	fmt::printfln("Result: {}", result)!;
};

// This function is called on a line above its declaration.
fn helper(x: int) int = {
	return x * 2;
};
