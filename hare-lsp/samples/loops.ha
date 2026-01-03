// Sample file for testing loop-related symbol resolution
use fmt;

// Test for loop with binding
export fn test_for_loop() void = {
	const items = [1, 2, 3, 4, 5];

	for (let i = 0z; i < len(items); i += 1) {
		const item = items[i];
		fmt::printfln("Item {}: {}", i, item)!;
	};
};

// Test for..in loop
export fn test_for_in_loop() void = {
	const numbers = [10, 20, 30];

	for (let num .. numbers) {
		fmt::printfln("Number: {}", num)!;
	};
};
