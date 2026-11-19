local H = require("tests.helpers")
local lint_scope = require("config.lint_scope")

local root = assert(vim.uv.fs_realpath(H.temp_root()))
local function git(args)
    local command = vim.list_extend({ "git" }, args)
    local result = vim.system(command, { cwd = root, text = true }):wait()
    assert(result.code == 0, result.stderr)
end

git({ "init", "-q" })
git({ "config", "user.email", "test@example.invalid" })
git({ "config", "user.name", "Test" })
local path = H.write(root .. "/sample.go", { "one", "two", "three" })
git({ "add", "sample.go" })
git({ "commit", "-qm", "baseline" })
H.write(path, { "one", "TWO", "three" })

local original_rules = package.loaded["config.conventions_local"]
local original_pack = package.loaded["tests.changed_lint_pack"]
local original_conventions = package.loaded["config.conventions"]
package.loaded["config.conventions_local"] = {
    { roots = { root }, module = "tests.changed_lint_pack" },
}
package.loaded["tests.changed_lint_pack"] = {
    policy = { external_lint = { trigger = "write", display = "changed" } },
}
package.loaded["config.conventions"] = nil

local bufnr = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(bufnr, path)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "TWO", "three" })
local diagnostics = {
    { lnum = 0, col = 0, message = "unchanged line" },
    { lnum = 1, col = 0, message = "changed line" },
    { lnum = 2, col = 0, message = "other unchanged line" },
}
H.assert_eq(
    lint_scope.filter_diagnostics(diagnostics, { { start_line = 1, end_line = 1 } }),
    { diagnostics[2] },
    "external lint diagnostics should be retained only on changed lines"
)
H.assert_eq(#diagnostics, 3, "filtering should not mutate the parser's diagnostic list")
local lsp_namespace = vim.api.nvim_create_namespace("test_lsp_diagnostics")
vim.diagnostic.set(lsp_namespace, vim.api.nvim_get_current_buf(), {
    { lnum = 0, col = 0, message = "LSP diagnostic outside changed range" },
})
H.assert_eq(
    vim.diagnostic.get(vim.api.nvim_get_current_buf(), { namespace = lsp_namespace })[1].message,
    "LSP diagnostic outside changed range",
    "changed-line filtering must not touch diagnostics from another namespace"
)
H.assert_eq(
    lint_scope.should_run(
        { external_lint = { trigger = "write", display = "changed" } },
        "BufReadPost",
        { { start_line = 1, end_line = 1 } }
    ),
    false,
    "VPP external lint should not run on initial read"
)
H.assert_eq(
    lint_scope.should_run({ external_lint = { trigger = "write", display = "changed" } }, "BufWritePost", {}),
    false,
    "VPP external lint should skip buffers with no changed lines"
)
H.assert_eq(
    lint_scope.should_run(
        { external_lint = { trigger = "write", display = "changed" } },
        "BufWritePost",
        { { start_line = 1, end_line = 1 } }
    ),
    true,
    "VPP external lint should run after saving changed buffers"
)

H.assert_eq(lint_scope.should_run({}, "BufReadPost"), true, "non-VPP lint trigger behavior should remain unchanged")
local clear_namespace = vim.api.nvim_create_namespace("test_external_lint_reset")
vim.diagnostic.set(clear_namespace, bufnr, { { lnum = 0, col = 0, message = "stale" } })
lint_scope.invalidate({
    get_namespace = function()
        return clear_namespace
    end,
}, { "fixture" }, bufnr)
H.assert_eq(
    vim.diagnostic.get(bufnr, { namespace = clear_namespace }),
    {},
    "clean saves should be able to clear stale linter diagnostics"
)

local function_parser_linter = {
    parser = function()
        return diagnostics
    end,
}
local lint_ranges = require("config.change_ranges").get(bufnr)
local scope = lint_scope.capture(bufnr, lint_ranges)
local wrapped_function_parser = lint_scope.wrap_linter(vim.deepcopy(function_parser_linter), bufnr, scope)
H.assert_eq(#wrapped_function_parser.parser("", bufnr, root), 1, "function parsers should filter before publishing")
lint_scope.capture(bufnr, lint_ranges)
H.assert_eq(
    #wrapped_function_parser.parser("", bufnr, root),
    0,
    "a newer lint generation should invalidate a pending older run"
)
scope = lint_scope.capture(bufnr, lint_ranges)
wrapped_function_parser = lint_scope.wrap_linter(vim.deepcopy(function_parser_linter), bufnr, scope)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "TWO", "three", "new" })
H.assert_eq(
    #wrapped_function_parser.parser("", bufnr, root),
    0,
    "diagnostics from a stale buffer revision should be suppressed"
)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "TWO", "three" })
local outside_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(outside_buf, root .. "-neighbor/sample.go")
vim.api.nvim_buf_set_lines(outside_buf, 0, -1, false, { "one", "TWO", "three" })
H.assert_eq(require("config.conventions").match(outside_buf), nil, "neighbor paths should not match the VPP rule")
local outside_linter = lint_scope.wrap_linter(vim.deepcopy(function_parser_linter), outside_buf)
H.assert_eq(#outside_linter.parser("", outside_buf, root), 3, "non-VPP parser results should remain unrestricted")

local published
local table_parser_linter = {
    parser = {
        on_chunk = function() end,
        on_done = function(publish)
            publish(diagnostics)
        end,
    },
}
scope = lint_scope.capture(bufnr, require("config.change_ranges").get(bufnr))
local wrapped_table_parser = lint_scope.wrap_linter(vim.deepcopy(table_parser_linter), bufnr, scope)
wrapped_table_parser.parser.on_done(function(result)
    published = result
end, bufnr, root)
assert(
    vim.wait(1000, function()
        return published ~= nil
    end),
    "streaming parser callback should publish asynchronously"
)
H.assert_eq(published, { diagnostics[2] }, "streaming parser results should filter before publishing")
local stale_scope = scope
local namespace = vim.api.nvim_create_namespace("test_stale_stream_parser")
local latest_diagnostic = { { lnum = 1, col = 0, message = "new generation" } }
vim.diagnostic.set(namespace, bufnr, latest_diagnostic)
lint_scope.capture(bufnr, require("config.change_ranges").get(bufnr))
local stale_published
local stale_table_parser = lint_scope.wrap_linter(vim.deepcopy(table_parser_linter), bufnr, stale_scope, {
    get_namespace = function()
        return namespace
    end,
})
stale_table_parser.parser.on_done(function(result)
    stale_published = result
end, bufnr, root)
assert(
    vim.wait(1000, function()
        return stale_published ~= nil
    end),
    "stale streaming parser callback should complete"
)
H.assert_eq(
    stale_published,
    latest_diagnostic,
    "an obsolete streaming parser must preserve diagnostics from the newer run"
)
local broken_parser = lint_scope.wrap_linter({
    parser = function()
        error("bad output")
    end,
}, bufnr, scope)
H.assert_eq(
    broken_parser.parser("output", bufnr, root),
    {},
    "synthetic parser errors outside changed lines should also be filtered"
)

vim.diagnostic.reset(lsp_namespace, vim.api.nvim_get_current_buf())
vim.api.nvim_buf_delete(outside_buf, { force = true })
vim.api.nvim_buf_delete(bufnr, { force = true })
package.loaded["config.conventions_local"] = original_rules
package.loaded["tests.changed_lint_pack"] = original_pack
package.loaded["config.conventions"] = original_conventions
