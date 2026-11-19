local H = require("tests.helpers")

local original_rules = package.loaded["config.conventions_local"]
local original_pack = package.loaded["tests.change_scope_pack"]
local original_conventions = package.loaded["config.conventions"]
package.loaded["config.conventions_local"] = {
    { roots = { "~/dev/vpp-*" }, module = "tests.change_scope_pack" },
}
package.loaded["tests.change_scope_pack"] = {
    policy = { format_on_save = false, changed_range_format = true, lsp_save_actions = false },
}
package.loaded["config.conventions"] = nil
package.loaded["config.save_policy"] = nil
local save_policy = require("config.save_policy")
local vpp_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(vpp_buf, vim.uv.os_homedir() .. "/dev/vpp-sample/main.go")
local outside_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(outside_buf, vim.uv.os_homedir() .. "/dev/personal/main.go")
local defaults = { timeout_ms = 2500, lsp_format = "never" }

H.assert_eq(save_policy.format_on_save(vpp_buf, defaults), nil, "VPP should skip automatic buffer formatting")
H.assert_eq(
    save_policy.format_on_save(outside_buf, defaults),
    defaults,
    "outside formatting defaults should remain unchanged"
)
H.assert_eq(save_policy.should_format_rust(vpp_buf), false, "VPP should skip Rust's save formatter")
H.assert_eq(save_policy.should_format_rust(outside_buf), true, "outside Rust formatting should remain enabled")
H.assert_eq(save_policy.should_format_changed(vpp_buf), true, "changed formatting should be enabled in VPP")
H.assert_eq(
    save_policy.should_format_changed(outside_buf),
    false,
    "changed formatting should be scoped to opted-in conventions"
)
H.assert_eq(save_policy.should_run_lsp_save_actions(vpp_buf), false, "VPP should skip automatic LSP edit actions")
H.assert_eq(
    save_policy.should_run_lsp_save_actions(outside_buf),
    true,
    "outside LSP save actions should remain enabled"
)
local captured_format_options
local original_conform = package.loaded.conform
package.loaded.conform = {
    format = function(options)
        captured_format_options = options
    end,
}
vim.api.nvim_buf_set_lines(outside_buf, 0, -1, false, { "one", "two", "three" })
vim.api.nvim_buf_set_mark(outside_buf, "<", 1, 2, {})
vim.api.nvim_buf_set_mark(outside_buf, ">", 2, 4, {})
local original_get_mode, original_getpos = vim.api.nvim_get_mode, vim.fn.getpos
vim.api.nvim_get_mode = function()
    return { mode = "V" }
end
vim.fn.getpos = function(mark)
    return mark == "v" and { 0, 1, 1, 0 } or { 0, 2, 1, 0 }
end
require("config.change_format").format_visual(outside_buf)
vim.api.nvim_get_mode, vim.fn.getpos = original_get_mode, original_getpos
H.assert_eq(
    captured_format_options.range,
    { start = { 1, 0 }, ["end"] = { 2, 3 } },
    "non-VPP Visual formatting should pass its explicit range to Conform"
)
package.loaded.conform = original_conform
local native_group = vim.api.nvim_create_augroup("test_native_lsp_save", { clear = true })
local native_autocmd = vim.api.nvim_create_autocmd("BufWritePre", {
    group = native_group,
    buffer = vpp_buf,
    desc = "vim.lsp: textDocument/willSave",
    callback = function() end,
})
local outside_autocmd = vim.api.nvim_create_autocmd("BufWritePre", {
    group = native_group,
    buffer = outside_buf,
    desc = "vim.lsp: textDocument/willSave",
    callback = function() end,
})
local notified, applied = 0, 0
local client = {
    offset_encoding = "utf-8",
    supports_method = function()
        return true
    end,
    notify = function()
        notified = notified + 1
    end,
    request_sync = function()
        return { result = {} }
    end,
}
local original_apply_text_edits = vim.lsp.util.apply_text_edits
vim.lsp.util.apply_text_edits = function()
    applied = applied + 1
end
save_policy.run_lsp_will_save(vpp_buf, { client })
H.assert_eq(notified, 1, "VPP should keep ordinary willSave notifications")
H.assert_eq(applied, 0, "VPP should suppress willSaveWaitUntil edits")
save_policy.run_lsp_will_save(outside_buf, { client })
H.assert_eq(applied, 1, "non-VPP buffers should retain willSaveWaitUntil edits")
vim.api.nvim_buf_set_name(vpp_buf, vim.uv.os_homedir() .. "/dev/personal/renamed.go")
save_policy.run_lsp_will_save(vpp_buf, { client })
H.assert_eq(applied, 2, "save policy should follow the current path after :saveas")
vim.lsp.util.apply_text_edits = original_apply_text_edits
vim.api.nvim_buf_set_name(vpp_buf, vim.uv.os_homedir() .. "/dev/vpp-sample/main.go")
save_policy.setup_lsp_save_handler(vpp_buf)
save_policy.setup_lsp_save_handler(outside_buf)
local found_native, found_replacement = false, false
for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ event = "BufWritePre", buffer = vpp_buf })) do
    found_native = found_native or autocmd.id == native_autocmd
    found_replacement = found_replacement or autocmd.desc == "Convention-aware LSP save handler"
end
H.assert_eq(found_native, false, "the native handler should be replaced with a policy-aware version")
H.assert_eq(found_replacement, true, "the policy-aware handler should be installed per buffer")
local outside_native, outside_replacement = false, false
for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ event = "BufWritePre", buffer = outside_buf })) do
    outside_native = outside_native or autocmd.id == outside_autocmd
    outside_replacement = outside_replacement or autocmd.desc == "Convention-aware LSP save handler"
end
H.assert_eq(outside_native, false, "outside buffers should replace the core handler too")
H.assert_eq(outside_replacement, true, "outside buffers should use a dynamic policy wrapper")

local change_format = require("config.change_format")
H.assert_eq(
    change_format.source_is_unchanged(vpp_buf, vim.api.nvim_buf_get_changedtick(vpp_buf)),
    true,
    "the captured source revision should be accepted before formatting starts"
)
vim.api.nvim_buf_set_lines(vpp_buf, 0, -1, false, { "changed during format" })
H.assert_eq(
    change_format.source_is_unchanged(vpp_buf, vim.api.nvim_buf_get_changedtick(vpp_buf) - 1),
    false,
    "formatting output must be discarded after the source revision changes"
)
local change_ranges = require("config.change_ranges")
local original_get_ranges = change_ranges.get
change_ranges.get = function(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "changed during Git inspection" })
    return { { start_line = 0, end_line = 0 } }
end
H.assert_eq(
    change_format.format_changed(vpp_buf),
    false,
    "changed formatting should stop if the source changes while Git ranges are calculated"
)
change_ranges.get = original_get_ranges
H.assert_eq(
    change_format.range_for_lines(0, 2, { "first", "second", "third" }),
    { start = { 1, 0 }, ["end"] = { 3, 5 } },
    "zero-based changed lines should become Conform's one-based range"
)

local supported = {
    get_formatter_config = function()
        return { range_args = function() end }
    end,
}
local unsupported = {
    get_formatter_config = function()
        return { range_args = nil }
    end,
}
H.assert_eq(
    change_format.validate_formatters(supported, { "stylua" }, vpp_buf),
    true,
    "native range formatters should be allowed"
)
H.assert_eq(
    change_format.validate_formatters(unsupported, { "prettier" }, vpp_buf),
    false,
    "best-effort formatters should be refused"
)
H.assert_eq(
    change_format.validate_output({ "keep this" }, { "" }),
    nil,
    "whitespace-only formatter output must not erase non-empty input"
)
H.assert_eq(
    change_format.validate_output({ "", " " }, { "" }),
    true,
    "whitespace-only input may remain whitespace-only"
)
H.assert_eq(
    change_format.changes_within_range(
        { "class Example {", "void f(int first,", "int second){}", "}" },
        { "class Example {", "void f(int first, int second){}", "}" },
        { start = { 3, 0 }, ["end"] = { 3, 99 } }
    ),
    false,
    "range format output that changes preceding lines should be rejected"
)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abc def ghi" })
H.assert_eq(
    change_format.changes_within_range({ "abc def ghi" }, { "XXX def YYY" }, { start = { 1, 4 }, ["end"] = { 1, 7 } }),
    false,
    "characterwise selection must reject changes elsewhere on the same line"
)
H.assert_eq(
    change_format.changes_within_range(
        { "abcDEF", "GHIjkl" },
        { "abcXYZ", "UVWjkl" },
        { start = { 1, 3 }, ["end"] = { 2, 3 } }
    ),
    true,
    "multi-line character selections may change their interior while preserving outside bytes"
)
H.assert_eq(
    change_format.range_for_visual({ 0, 1, 4, 0 }, { 0, 1, 7, 0 }, "v", { "abc def ghi" }),
    { start = { 1, 3 }, ["end"] = { 1, 7 } },
    "inclusive character selection should use byte offsets around the live selection"
)
H.assert_eq(
    change_format.range_for_visual({ 0, 1, 4, 0 }, { 0, 1, 7, 0 }, "v", { "abc def ghi" }, "exclusive"),
    { start = { 1, 3 }, ["end"] = { 1, 6 } },
    "exclusive character selection should exclude the cursor character"
)
H.assert_eq(
    change_format.range_for_visual({ 0, 1, 7, 0 }, { 0, 1, 4, 0 }, "v", { "abc def ghi" }, "exclusive"),
    { start = { 1, 3 }, ["end"] = { 1, 6 } },
    "reversed exclusive selections should preserve the same selected bytes"
)
H.assert_eq(
    change_format.range_for_visual({ 0, 1, 4, 0 }, { 0, 1, 4, 0 }, "v", { "abc def ghi" }, "exclusive"),
    { start = { 1, 3 }, ["end"] = { 1, 4 } },
    "a one-character exclusive selection should still include the anchor character"
)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "", "" })
H.assert_eq(
    change_format.range_for_visual({ 0, 1, 1, 0 }, { 0, 2, 1, 0 }, "v", { "", "" }),
    { start = { 1, 0 }, ["end"] = { 2, 0 } },
    "empty-line Visual positions should never produce negative columns"
)
local no_formatter_buffer = { "unchanged" }
vim.api.nvim_buf_set_lines(vpp_buf, 0, -1, false, no_formatter_buffer)
package.loaded.conform = {
    list_formatters_to_run = function()
        return {}
    end,
}
original_get_mode, original_getpos = vim.api.nvim_get_mode, vim.fn.getpos
vim.api.nvim_get_mode = function()
    return { mode = "V" }
end
vim.fn.getpos = function(mark)
    return mark == "v" and { 0, 1, 1, 0 } or { 0, 1, 1, 0 }
end
H.assert_eq(
    change_format.format_visual(vpp_buf),
    false,
    "Visual formatting without an available formatter should report failure"
)
vim.api.nvim_get_mode, vim.fn.getpos = original_get_mode, original_getpos
package.loaded.conform = original_conform
H.assert_eq(
    vim.api.nvim_buf_get_lines(vpp_buf, 0, -1, false),
    no_formatter_buffer,
    "Visual formatting without an available formatter must leave the buffer unchanged"
)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdef", "ghijkl" })
H.assert_eq(
    change_format.range_for_visual({ 0, 1, 3, 0 }, { 0, 2, 4, 0 }, "v", { "abcdef", "ghijkl" }),
    { start = { 1, 2 }, ["end"] = { 2, 4 } },
    "multi-line character selections should extend to the endpoint on the final row"
)
H.assert_eq(
    change_format.range_for_visual({ 0, 2, 4, 0 }, { 0, 1, 3, 0 }, "v", { "abcdef", "ghijkl" }),
    { start = { 1, 2 }, ["end"] = { 2, 4 } },
    "reversed multi-line character selections should preserve the same region"
)
H.assert_eq(
    change_format.visual_rows({ 0, 4, 1, 0 }, { 0, 2, 1, 0 }),
    { start_line = 1, end_line = 3 },
    "active Visual anchor and cursor rows should normalize independent of direction"
)

vim.api.nvim_buf_delete(vpp_buf, { force = true })
vim.api.nvim_buf_delete(outside_buf, { force = true })
package.loaded["config.conventions_local"] = original_rules
package.loaded["tests.change_scope_pack"] = original_pack
package.loaded["config.conventions"] = original_conventions
package.loaded["config.save_policy"] = nil
