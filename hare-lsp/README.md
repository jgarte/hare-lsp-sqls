# hare-lsp

## Build

    make build

## Usage

Start the language server with a Unix socket path:

    ./hare-lsp -s /tmp/hare-lsp.sock

Or configure a client to interact with it via stdin using:

    ./hare-lsp -S

Logging is always done to stderr. For development and debugging, socket usage is
most convenient.

## Configuration

### Neovim

For socket usage, in `init.lua`:

```lua
vim.lsp.config("hare_lsp", {
  cmd = vim.lsp.rpc.connect("/tmp/hare-lsp.sock"),
  filetypes = { "hare" },
  root_markers = { ".git" },
})
```

For regular usage, copy `hare-lsp` into `$PATH` and use:

```lua
vim.lsp.config("hare_lsp", {
  cmd = { "hare-lsp", "-S"},
  filetypes = { "hare" },
  root_markers = { ".git" },
})
```

## Features

Currently implemented:

- textDocument/definition: Jump to definition
  - works for functions, variables, constants and modules.
  - does not work for field access.
- textDocument/hover:
  - returns info for symbol under cursor.
  - for variables of inferred type, only shows `<inferred>`.
- textDocument/publishDiagnostics:
  - sends diagnostics only for parsing errors.
  - does not validate semantic errors.
- textDocument/documentSymbol:
  - lists all symbols in file

Pending:

- textDocument/typeDefinition
  - doable for non-inferred types
- workspace/symbol: list all symbols in workspace
- textDocument/rename: Rename a reference
  - proper implementation of the rename feature requires type inference for many
    use cases. However, renaming variables inside a function and other simple
    cases might be feasible.
- textDocument/references
  - doable for non-inferred types, and non-dependant modules
- textDocument/documentHighlight:
  - doable

No idea:

- textDocument/completion
  - not explored yet
- textDocument/signatureHelp
  - doable for non-inferred types. Unclear how this differs from
    textDocument/hover.

Blocked

- textDocument/formatting:
  - formatting for Harehould be first implemented outside the LSP
- textDocument/inlayHint:
  - useless without type inference

## Requirements

- https://git.sr.ht/~sircmpwn/hare-json
- https://git.sr.ht/~sircmpwn/hare

## Implementation Notes

All debug and error logs are written to stderr. The Unix socket is used for LSP
communication.
