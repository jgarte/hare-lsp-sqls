// Sample file for testing basic symbol resolution
use fmt;

// Top-level constant
const MESSAGE: str = "Hello, world!";

// Top-level global
let counter: int = 0;

// Function with parameters and local variables
export fn greet(name: str, count: int) void = {
	const greeting = fmt::asprintf("Hello, {}!", name)!;
	defer free(greeting);

	let i: int = 0;
	for (i < count; i += 1) {
		fmt::println(greeting)!;
	};
};

// Function with nested scopes
export fn process_data() void = {
	let x: int = 10;

	if (x > 5) {
		const msg = "x is large";
		fmt::println(msg)!;
	} else {
		const msg = "x is small";
		fmt::println(msg)!;
	};

	// Match expression with bindings
	const value: (int | str) = 42;
	match (value) {
	case let n: int =>
		fmt::printfln("Got number: {}", n)!;
	case let s: str =>
		fmt::printfln("Got string: {}", s)!;
	};
};
