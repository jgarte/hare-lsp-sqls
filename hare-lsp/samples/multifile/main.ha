// Main file that uses functions from helper.ha in the same module.

export fn main() void = {
	// This calls helper_function defined in helper.ha.
	const result = helper_function();

	// This uses HELPER_CONSTANT from helper.ha.
	const value = HELPER_CONSTANT;
};
