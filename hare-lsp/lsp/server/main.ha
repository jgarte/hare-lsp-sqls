// Copyright 2025 Hugo Osvaldo Barrera
// SPDX-License-Identifier: ISC
// Main entry point for the Hare LSP server

use getopt;
use log;
use lsp;
use os;

export fn main() void = {
	const help: []getopt::help = [
		"Hare Language Server",
		('s', "socket", "Unix socket path"),
		('S', "Use stdin/stdout"),
	];

	const cmd = getopt::parse(os::args, help...);
	defer getopt::finish(&cmd);

	let use_stdio = false;
	let socket_path: (str | void) = void;

	for (let opt .. cmd.opts) {
		switch (opt.0) {
		case 's' =>
			socket_path = opt.1;
		case 'S' =>
			use_stdio = true;
		case =>
			getopt::printusage(os::stderr, os::args[0], help)!;
			os::exit(os::status::FAILURE);
		};
	};

	if (use_stdio && !(socket_path is void)) {
		log::printfln("Error: cannot use both -s and -S");
		os::exit(os::status::FAILURE);
	};
	if (!use_stdio && socket_path is void) {
		getopt::printusage(os::stderr, os::args[0], help)!;
		os::exit(os::status::FAILURE);
	};

	if (use_stdio) {
		match (serve_stdio()) {
		case void =>
			log::printfln("Server exited normally");
		case let err: lsp::error =>
			log::printfln("Server error: {}", lsp::strerror(err));
			os::exit(os::status::FAILURE);
		};
	} else {
		match (serve(socket_path as str)) {
		case void =>
			log::printfln("Server exited normally");
		case let err: lsp::error =>
			log::printfln("Server error: {}", lsp::strerror(err));
			os::exit(os::status::FAILURE);
		};
	};
};
