// Sample file with intentional syntax error for testing diagnostics.

use fmt;

export fn main() void = {
	// Missing semicolon after the string:
	const message = "hello"
	fmt::println(message)!;
};
