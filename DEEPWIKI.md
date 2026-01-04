# LSP Implementation Comparison: hare-lsp and sqls

This monorepo contains two language server implementations for comparative study:

- **hare-lsp**: LSP for the Hare programming language, written in Hare
- **sqls**: LSP for SQL, written in Go

## Project Goal

Port sqls to Hare with a minimal implementation:
- SQLite only (no MySQL, PostgreSQL, etc.)
- No YAML configuration
- Database path passed via CLI argument
- Core LSP features: completion, hover, definition

---

## Directory Structure

```
hare-lsp-sqls/
├── hare-lsp/          # Hare LSP implementation (~5,400 lines)
│   ├── lsp/
│   │   ├── protocol.ha        # JSON-RPC 2.0 protocol
│   │   ├── types.ha           # LSP types and error codes
│   │   ├── server/            # Server implementation
│   │   └── client/            # Test client
│   └── samples/               # Test Hare files
│
└── sqls/              # SQL LSP implementation (Go)
    ├── main.go                # Entry point
    ├── ast/                   # SQL AST definitions
    ├── token/                 # SQL tokenizer/lexer
    ├── parser/                # SQL parser
    ├── dialect/               # Database dialects
    └── internal/
        ├── lsp/               # LSP protocol types
        ├── handler/           # LSP request handlers
        ├── database/          # Database connections
        ├── completer/         # Completion engine
        └── config/            # YAML configuration
```

---

## Architecture Comparison

### Entry Points

| Aspect | hare-lsp | sqls |
|--------|----------|------|
| File | `lsp/server/main.ha` | `main.go` |
| Connection modes | Unix socket (`-s`) or stdio (`-S`) | stdio only |
| Config | None (stateless) | YAML file (`-config`) or default location |

**hare-lsp entry:**
```hare
export fn main() void = {
    // Parse -s (socket) or -S (stdio) arguments
    // Call serve(socket_path) or serve_stdio()
};
```

**sqls entry:**
```go
func main() {
    app := &cli.App{
        Flags: []cli.Flag{
            &cli.StringFlag{Name: "config"},
            &cli.StringFlag{Name: "log"},
        },
        Action: serve,
    }
    app.Run(os.Args)
}
```

**For Hare port:** Add `-db <path>` argument for SQLite database path.

---

### JSON-RPC Protocol Implementation

| Aspect | hare-lsp | sqls |
|--------|----------|------|
| File | `lsp/protocol.ha` | Uses `github.com/sourcegraph/jsonrpc2` |
| Message format | `Content-Length: N\r\n\r\n{JSON}` | Same (LSP standard) |
| Implementation | Manual parsing | External library |

**hare-lsp protocol (manual implementation):**
```hare
// lsp/protocol.ha - Key functions
export fn read_message(stream: io::handle) (request | response | error) = {
    // 1. Read "Content-Length: N\r\n\r\n"
    // 2. Read N bytes of JSON
    // 3. Parse into request or response
};

export fn write_message(stream: io::handle, msg: response) (void | error) = {
    // 1. Serialize response to JSON
    // 2. Write "Content-Length: N\r\n\r\n{JSON}"
};

export type request = struct {
    jsonrpc: str,
    id: request_id,           // i64 | str | void (void = notification)
    method: str,
    params: (json::value | void),
};

export type response = struct {
    jsonrpc: str,
    id: request_id,
    result: (json::value | void),
    error_val: (response_error | void),
};
```

**sqls protocol (library-based):**
```go
// Uses jsonrpc2.HandlerWithError for dispatch
conn := jsonrpc2.NewConn(
    context.Background(),
    jsonrpc2.NewBufferedStream(stdrwc{}, jsonrpc2.VSCodeObjectCodec{}),
    handler,
)
```

**For Hare port:** Reuse hare-lsp's `protocol.ha` directly.

---

### Server State Management

| Aspect | hare-lsp | sqls |
|--------|----------|------|
| File | `lsp/server/server.ha` | `internal/handler/handler.go` |
| Document cache | `document_cache` (slice) | `files map[string]*File` |
| Database state | N/A | `worker`, `dbConn`, config |

**hare-lsp state:**
```hare
type server_state = struct {
    initialized: bool,
    shutdown: bool,
    documents: document_cache,  // []cached_document
};

type cached_document = struct {
    uri: str,
    content: []u8,
    ast: (*ast::subunit | void),  // Lazy parsing
};
```

**sqls state:**
```go
type Server struct {
    files    map[string]*File      // Open documents
    worker   *database.Worker      // Background cache worker
    dbConn   *database.DBConnection
    curDBCfg *database.DBConfig
    // ... config fields
}
```

**For Hare port:** Add database handle and schema cache to server state.

---

### Request Routing

Both use method-based dispatch in the main handler.

**hare-lsp dispatch (`server.ha:run_session`):**
```hare
fn run_session(state: *server_state, stream: io::handle) (void | error) = {
    for (!state.shutdown) {
        const msg = protocol::read_message(stream)?;
        match (msg) {
        case let req: protocol::request =>
            const resp = handle_request(state, &req);
            protocol::write_message(stream, resp)?;
        };
    };
};

fn handle_request(state: *server_state, req: *protocol::request) protocol::response = {
    switch (req.method) {
    case "initialize" => return handle_initialize(state, req);
    case "textDocument/hover" => return handle_hover(state, req);
    case "textDocument/definition" => return handle_definition(state, req);
    case "textDocument/documentSymbol" => return handle_document_symbol(state, req);
    case "textDocument/didOpen" => return handle_did_open(state, req);
    // ...
    };
};
```

**sqls dispatch (`handler.go:Handle`):**
```go
func (s *Server) Handle(ctx context.Context, conn *jsonrpc2.Conn, req *jsonrpc2.Request) (interface{}, error) {
    switch req.Method {
    case "initialize":
        return s.handleInitialize(ctx, conn, req)
    case "textDocument/completion":
        return s.handleTextDocumentCompletion(ctx, conn, req)
    case "textDocument/hover":
        return s.handleTextDocumentHover(ctx, conn, req)
    // ...
    }
}
```

---

### LSP Capabilities Comparison

| Feature | hare-lsp | sqls | Port Priority |
|---------|----------|------|---------------|
| `textDocument/completion` | No | Yes | High |
| `textDocument/hover` | Yes | Yes | High |
| `textDocument/definition` | Yes | Yes | Medium |
| `textDocument/documentSymbol` | Yes | No | Low |
| `textDocument/formatting` | No | Yes | Low |
| `textDocument/rename` | No | Yes | Low |
| `textDocument/signatureHelp` | No | Yes | Medium |
| `publishDiagnostics` | Yes (parse errors) | No | Low |

**hare-lsp capabilities advertised:**
```hare
// In handle_initialize
"capabilities": {
    "textDocumentSync": 1,
    "definitionProvider": true,
    "hoverProvider": true,
    "documentSymbolProvider": true
}
```

**sqls capabilities advertised:**
```go
ServerCapabilities{
    TextDocumentSync:              lsp.TDSKFull,
    HoverProvider:                 true,
    CompletionProvider:            &lsp.CompletionOptions{TriggerCharacters: []string{".", "("}},
    SignatureHelpProvider:         &lsp.SignatureHelpOptions{TriggerCharacters: []string{"(", ","}},
    DefinitionProvider:            true,
    DocumentFormattingProvider:    true,
    DocumentRangeFormattingProvider: true,
    RenameProvider:                true,
}
```

---

## Completion Implementation (sqls)

The completion system is the most complex feature to port.

### File: `internal/handler/completion.go`

```go
func (s *Server) handleTextDocumentCompletion(ctx context.Context, conn *jsonrpc2.Conn, req *jsonrpc2.Request) (interface{}, error) {
    var params lsp.CompletionParams
    json.Unmarshal(*req.Params, &params)

    f := s.files[params.TextDocument.URI]
    c := completer.NewCompleter(s.worker.Cache())

    return c.Complete(f.Text, params, s.getConfig().LowercaseKeywords)
}
```

### File: `internal/completer/completer.go`

**Completion types detected by context:**
```go
const (
    CompletionTypeKeyword        // SQL keywords (SELECT, WHERE, etc.)
    CompletionTypeFunction       // SQL functions (COUNT, SUM, etc.)
    CompletionTypeColumn         // Table columns
    CompletionTypeTable          // Table names
    CompletionTypeReferencedTable // Foreign key suggestions
    CompletionTypeView           // View names
    CompletionTypeSubQuery       // Subquery aliases
    CompletionTypeSchema         // Schema names
)
```

**Completion flow:**
1. Parse SQL document into AST
2. Find cursor position in AST
3. Determine completion context (after SELECT, in WHERE, etc.)
4. Generate candidates from:
   - SQL keywords
   - Database schema cache (tables, columns)
   - Document context (aliases, subqueries)

**For Hare port:** Implement minimal completion:
- Keywords (hardcoded list)
- Table names (from SQLite `sqlite_master`)
- Column names (from `PRAGMA table_info`)

---

## Hover Implementation

### hare-lsp hover (`lsp/server/hover.ha`)

```hare
fn handle_hover(state: *server_state, req: *protocol::request) protocol::response = {
    // 1. Extract position from params
    const params = parse_hover_params(req.params)?;

    // 2. Find identifier at position
    const doc = get_document(state, params.uri)?;
    const ident = find_qualified_ident_at_position(doc, params.position)?;

    // 3. Look up symbol definition
    const symbol = match (ident) {
    case qualified =>
        // Resolve module::name
        find_symbol_in_external_module(ident.module, ident.name);
    case simple =>
        // Search current file
        find_in_ast(doc.ast, ident.name, params.position);
    };

    // 4. Format hover content
    return make_hover_response(symbol);
};
```

### sqls hover (`internal/handler/hover.go`)

```go
func hover(text string, params lsp.HoverParams, dbCache *database.DBCache) (*lsp.Hover, error) {
    // 1. Parse SQL and find token at position
    parsed, _ := parser.Parse(text)
    nodeWalker := parseutil.NewNodeWalker(parsed, params.Position)

    // 2. Get identifier (handles table.column syntax)
    mi := nodeWalker.CurNodeMemberIdentifier()

    // 3. Look up in database cache
    if mi != nil {
        // Member identifier: table.column
        tableName := mi.Parent.String()
        colName := mi.Child.String()
        col := dbCache.Column(tableName, colName)
        return formatColumnHover(col)
    }

    // 4. Check if it's a table name
    ident := nodeWalker.CurNodeIdentifier()
    if table := dbCache.Table(ident.String()); table != nil {
        return formatTableHover(table)
    }
}
```

**Hover content for columns (sqls):**
```markdown
| Column | Type | Null | Key | Default | Extra |
|--------|------|------|-----|---------|-------|
| id | INT | NO | PRI | NULL | auto_increment |
```

**For Hare port:** Query SQLite metadata:
```sql
-- Get table columns
PRAGMA table_info(tablename);

-- Get table list
SELECT name FROM sqlite_master WHERE type='table';
```

---

## SQL Parser Comparison

### sqls parser architecture

```
sqls/
├── token/
│   ├── lexer.go      # Tokenizes SQL into tokens
│   └── kind.go       # Token types (Keyword, Identifier, etc.)
├── parser/
│   ├── parser.go     # Converts tokens to AST
│   └── parseutil/    # AST walking utilities
└── ast/
    └── ast.go        # AST node types
```

**Token types (`token/kind.go`):**
```go
const (
    SQLKeyword          // SELECT, FROM, WHERE, etc.
    Ident               // Identifiers
    Number              // Numeric literals
    String              // String literals
    Operator            // +, -, *, /, =, etc.
    Comma, Period, LParen, RParen
    Whitespace, Comment
)
```

**AST nodes (`ast/ast.go`):**
```go
type Node interface {
    Pos() token.Pos
    End() token.Pos
    String() string
}

type Identifier struct { ... }           // Simple name
type MemberIdentifier struct {           // table.column
    Parent *Identifier
    Child  *Identifier
}
type Aliased struct {                    // expr AS alias
    RealName *Identifier
    AliasedName *Identifier
}
type FunctionLiteral struct { ... }      // COUNT(*), SUM(col)
type Parenthesis struct { ... }          // (subquery)
```

### hare-lsp parser (uses Hare standard library)

```hare
// Uses hare::parse, hare::lex, hare::ast from stdlib
use hare::parse;
use hare::ast;

fn parse_document(content: []u8) (*ast::subunit | parse::error) = {
    return parse::subunit(content);
};
```

**For Hare port:** Need to implement SQL tokenizer and parser from scratch, or port sqls's parser to Hare.

---

## Database Schema Caching (sqls)

### File: `internal/database/cache.go`

```go
type DBCache struct {
    defaultSchema     string
    Schemas           map[string]string        // schema -> canonical name
    SchemaTables      map[string][]string      // schema -> tables
    ColumnsWithParent map[string][]*ColumnDesc // table -> columns
    ForeignKeys       []*ForeignKey
}

type ColumnDesc struct {
    Schema  string
    Table   string
    Name    string
    Type    string  // VARCHAR(255), INT, etc.
    Null    string  // YES/NO
    Key     string  // PRI, UNI, MUL
    Default sql.NullString
    Extra   string  // auto_increment, etc.
}
```

### File: `internal/database/worker.go`

```go
type Worker struct {
    dbRepo  DBRepository
    dbCache *DBCache
    update  chan struct{}
}

func (w *Worker) Start() {
    go func() {
        for {
            select {
            case <-w.update:
                // Refresh cache in background
                w.dbCache = generateCache(w.dbRepo)
            }
        }
    }()
}
```

**For Hare port (simplified):**
```hare
type db_cache = struct {
    tables: []str,
    columns: [](str, []column_desc),  // (table_name, columns)
};

type column_desc = struct {
    name: str,
    type_name: str,
    notnull: bool,
    pk: bool,
};

fn load_cache(db: *sqlite::database) db_cache = {
    // Query sqlite_master for tables
    // Query PRAGMA table_info for each table
};
```

---

## Key Files to Study

### For LSP Protocol (reuse from hare-lsp)
- `hare-lsp/lsp/protocol.ha` - JSON-RPC implementation
- `hare-lsp/lsp/types.ha` - LSP type definitions

### For Server Architecture (reference from hare-lsp)
- `hare-lsp/lsp/server/server.ha` - Main loop and dispatch
- `hare-lsp/lsp/server/document.ha` - Document caching

### For SQL Features (port from sqls)
- `sqls/internal/handler/completion.go` - Completion handler
- `sqls/internal/handler/hover.go` - Hover handler
- `sqls/internal/completer/completer.go` - Completion engine
- `sqls/parser/parser.go` - SQL parser
- `sqls/token/lexer.go` - SQL tokenizer
- `sqls/internal/database/cache.go` - Schema caching

---

## Implementation Roadmap

### Phase 1: Foundation
1. Add CLI argument parsing for `-db <path>`
2. Add SQLite connection handling
3. Load schema into cache on startup

### Phase 2: Core Features
1. Implement SQL tokenizer
2. Implement basic SQL parser (SELECT, INSERT, UPDATE, DELETE)
3. Implement completion (tables, columns, keywords)
4. Implement hover (table/column info)

### Phase 3: Polish
1. Definition (jump to alias definition)
2. Signature help (INSERT column hints)
3. Error handling and edge cases

---

## SQLite-Specific Queries

```sql
-- List all tables
SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';

-- Get column info for a table
PRAGMA table_info(tablename);
-- Returns: cid, name, type, notnull, dflt_value, pk

-- Get foreign keys
PRAGMA foreign_key_list(tablename);

-- Get indexes
PRAGMA index_list(tablename);
```

---

## Comparison: Error Handling

| Aspect | hare-lsp | sqls |
|--------|----------|------|
| Style | Tagged unions (`void \| error`) | Go `error` returns |
| Propagation | `?` operator | `if err != nil` |
| LSP errors | `response_error` struct | `jsonrpc2.Error` |

**hare-lsp error handling:**
```hare
fn handle_request(req: *request) (response | error) = {
    const doc = get_document(req.uri)?;  // ? propagates error
    const result = process(doc)?;
    return make_response(result);
};
```

**sqls error handling:**
```go
func (s *Server) handleRequest(req *Request) (interface{}, error) {
    doc, err := s.getDocument(req.URI)
    if err != nil {
        return nil, err
    }
    return s.process(doc)
}
```

---

## Notes for Porting

1. **No goroutines in Hare** - Background caching will need different approach (lazy loading or upfront sync)

2. **No YAML library needed** - Database path comes from CLI

3. **SQLite binding** - Need `hare-sqlite` or similar binding

4. **Simpler completion** - No need for dialect-specific keywords, just SQLite SQL

5. **Position tracking** - Both use 0-indexed lines/columns for LSP, but internal representations differ

6. **Memory management** - Hare uses explicit allocation; consider arena allocator for request handling
