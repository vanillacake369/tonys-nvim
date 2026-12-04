local H = require("tests.helpers")
local rename = require("config.terraform_rename")

local function symbol_range(line, symbol)
    local start_col, end_col = assert(line:find(symbol, 1, true))
    return { start = { line = 0, character = start_col - 1 }, ["end"] = { line = 0, character = end_col } }
end

local function exercise_rename(
    lines,
    definition_line,
    reference_line,
    expected_kind,
    from_reference,
    stale_before_apply
)
    local bufnr = vim.api.nvim_create_buf(true, false)
    local path = H.temp_root() .. "/main.tf"
    vim.api.nvim_buf_set_name(bufnr, path)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.bo[bufnr].filetype = "terraform"
    vim.api.nvim_set_current_buf(bufnr)

    local old_name = expected_kind == "variable" and "instance_name" or "aws_region"
    local cursor_row = from_reference and reference_line or definition_line
    local cursor_line = lines[cursor_row + 1]
    local cursor_col = assert(cursor_line:find(old_name, 1, true)) - 1
    vim.api.nvim_win_set_cursor(0, { cursor_row + 1, cursor_col })
    local def_range = symbol_range(lines[definition_line + 1], old_name)
    def_range.start.line, def_range["end"].line = definition_line, definition_line
    local prefix = expected_kind == "variable" and "var." or "local."
    local ref_range = symbol_range(lines[reference_line + 1], prefix .. old_name)
    ref_range.start.line, ref_range["end"].line = reference_line, reference_line

    local client = {
        name = "terraformls",
        offset_encoding = "utf-8",
        supports_method = function()
            return true
        end,
        request_sync = function(_, method, params)
            if method == "textDocument/definition" then
                return {
                    result = {
                        {
                            targetUri = vim.uri_from_fname(path),
                            targetSelectionRange = def_range,
                        },
                    },
                }
            end
            H.assert_eq(method, "textDocument/references", "PoC should use semantic references")
            H.assert_eq(params.position.line, definition_line, "references should be requested from the declaration")
            return { result = { { uri = vim.uri_from_fname(path), range = ref_range } } }
        end,
    }
    local old_get_clients = vim.lsp.get_clients
    local old_input, old_select = vim.ui.input, vim.ui.select
    local old_apply = vim.lsp.util.apply_workspace_edit
    local old_notify = vim.notify
    local captured_edit, captured_prompt, captured_preview, warning
    vim.lsp.get_clients = function()
        return { client }
    end
    vim.ui.input = function(_, callback)
        callback(expected_kind == "variable" and "instance_label" or "region_name")
    end
    vim.ui.select = function(_, opts, callback)
        captured_prompt = opts.prompt
        if stale_before_apply then
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                'variable "instance_name" {',
                'variable "instance_name" {',
                "  type = string",
                "}",
                "  tags = { Name = var.instance_name }",
                'resource "aws_instance" "app_server" {',
                "  tags = { Name = var.instance_name }",
                "}",
            })
        end
        callback("Apply")
    end
    vim.lsp.util.apply_workspace_edit = function(edit)
        captured_edit = edit
    end
    vim.notify = function(message)
        if message:find("Proposed edits:", 1, true) then
            captured_preview = message
        else
            warning = message
        end
    end

    rename.rename(bufnr)

    vim.lsp.get_clients = old_get_clients
    vim.ui.input, vim.ui.select = old_input, old_select
    vim.lsp.util.apply_workspace_edit = old_apply
    vim.notify = old_notify

    if stale_before_apply then
        H.assert_eq(captured_edit, nil, "stale edits must be rejected after the preview")
        H.assert_eq(
            warning:find("changed", 1, true) ~= nil,
            true,
            "stale edit rejection should explain the source change"
        )
        vim.api.nvim_buf_delete(bufnr, { force = true })
        return
    end
    H.assert_eq(
        captured_prompt and captured_prompt:find(expected_kind, 1, true) ~= nil,
        true,
        "confirmation should name the symbol kind; warning: " .. tostring(warning)
    )
    local expected_name = expected_kind == "variable" and "instance_label" or "region_name"
    H.assert_eq(captured_preview:find(expected_name, 1, true) ~= nil, true, "confirmation should show proposed edits")
    local edit_count = 0
    for _, changes in pairs(captured_edit.changes) do
        for _, edit in ipairs(changes) do
            edit_count = edit_count + 1
            H.assert_eq(edit.newText, expected_name, "edit should use the requested new identifier")
        end
    end
    H.assert_eq(edit_count, 2, "declaration and semantic reference should both be edited")
    vim.api.nvim_buf_delete(bufnr, { force = true })
end

exercise_rename({
    'variable "instance_name" {',
    "  type = string",
    "}",
    'resource "aws_instance" "app_server" {',
    "  tags = { Name = var.instance_name }",
    "}",
}, 0, 4, "variable")
exercise_rename({
    'variable "instance_name" {',
    "  type = string",
    "}",
    'resource "aws_instance" "app_server" {',
    "  tags = { Name = var.instance_name }",
    "}",
}, 0, 4, "variable", true)
exercise_rename({
    'variable "instance_name" {',
    "  type = string",
    "}",
    'resource "aws_instance" "app_server" {',
    "  tags = { Name = var.instance_name }",
    "}",
}, 0, 4, "variable", false, true)

exercise_rename({
    "locals {",
    '  aws_region = "us-east-1"',
    "}",
    'provider "aws" {',
    "  region = local.aws_region",
    "}",
}, 1, 4, "local")
exercise_rename({
    "locals {",
    '  aws_region = "us-east-1"',
    "}",
    'provider "aws" {',
    "  region = local.aws_region",
    "}",
}, 1, 4, "local", true)

local collision_buf = vim.api.nvim_create_buf(true, false)
local collision_path = H.temp_root() .. "/main.tf"
local collision_lines = {
    'variable "instance_name" {',
    "  type = string",
    "}",
    'resource "aws_instance" "app_server" {',
    "  tags = { Name = var.instance_name }",
    "}",
}
H.write(collision_path, collision_lines)
H.write(collision_path:gsub("%.tf$", ".tf.json"), { '{"variable":{"instance_label":{"type":"string"}}}' })
vim.api.nvim_buf_set_name(collision_buf, collision_path)
vim.api.nvim_buf_set_lines(collision_buf, 0, -1, false, collision_lines)
vim.bo[collision_buf].filetype = "terraform"
vim.api.nvim_set_current_buf(collision_buf)
vim.api.nvim_win_set_cursor(0, { 1, 12 })
local collision_range = symbol_range(collision_lines[5], "var.instance_name")
collision_range.start.line, collision_range["end"].line = 4, 4
local collision_client = {
    name = "terraformls",
    offset_encoding = "utf-8",
    supports_method = function()
        return true
    end,
    request_sync = function(_, method)
        H.assert_eq(method, "textDocument/references", "collision check must follow semantic reference lookup")
        return { result = { { uri = vim.uri_from_fname(collision_path), range = collision_range } } }
    end,
}
local collision_old_clients, collision_old_input = vim.lsp.get_clients, vim.ui.input
local collision_old_select, collision_old_apply, collision_old_notify =
    vim.ui.select, vim.lsp.util.apply_workspace_edit, vim.notify
local collision_applied, collision_warning = false, nil
vim.lsp.get_clients = function()
    return { collision_client }
end
vim.ui.input = function(_, callback)
    callback("instance_label")
end
vim.ui.select = function()
    error("a colliding Terraform name must be rejected before confirmation")
end
vim.lsp.util.apply_workspace_edit = function()
    collision_applied = true
end
vim.notify = function(message)
    collision_warning = message
end
rename.rename(collision_buf)
vim.lsp.get_clients, vim.ui.input, vim.ui.select = collision_old_clients, collision_old_input, collision_old_select
vim.lsp.util.apply_workspace_edit, vim.notify = collision_old_apply, collision_old_notify
H.assert_eq(collision_applied, false, "a rename must not create a duplicate declaration")
H.assert_eq(
    collision_warning:find("already exists", 1, true) ~= nil,
    true,
    "the collision should explain why rename stopped"
)
vim.api.nvim_buf_delete(collision_buf, { force = true })

local cross_root = H.temp_root()
local declaration_path = H.write(cross_root .. "/variables.tf", {
    'variable "instance_name" {',
    "  type = string",
    "}",
})
local reference_path = H.write(cross_root .. "/main.tf", {
    'output "name" {',
    "  value = var.instance_name",
    "}",
})
local declaration_buf = vim.fn.bufadd(declaration_path)
local reference_buf = vim.fn.bufadd(reference_path)
vim.fn.bufload(declaration_buf)
vim.fn.bufload(reference_buf)
vim.bo[declaration_buf].filetype = "terraform"
vim.bo[reference_buf].filetype = "terraform"
vim.api.nvim_set_current_buf(reference_buf)
local cross_ref_range = symbol_range("  value = var.instance_name", "var.instance_name")
cross_ref_range.start.line, cross_ref_range["end"].line = 1, 1
local cross_client = {
    name = "terraformls",
    offset_encoding = "utf-8",
    supports_method = function()
        return true
    end,
    request_sync = function(_, method)
        if method == "textDocument/definition" then
            return {
                result = {
                    {
                        targetUri = vim.uri_from_fname(declaration_path),
                        targetSelectionRange = {
                            start = { line = 0, character = 10 },
                            ["end"] = { line = 0, character = 23 },
                        },
                    },
                },
            }
        end
        H.assert_eq(method, "textDocument/references", "cross-file rename should request semantic references")
        return { result = { { uri = vim.uri_from_fname(reference_path), range = cross_ref_range } } }
    end,
}
local cross_old_clients, cross_old_input, cross_old_select = vim.lsp.get_clients, vim.ui.input, vim.ui.select
local cross_old_apply, cross_old_notify = vim.lsp.util.apply_workspace_edit, vim.notify
local cross_edit
vim.lsp.get_clients = function()
    return { cross_client }
end
vim.ui.input = function(_, callback)
    callback("instance_label")
end
vim.ui.select = function(_, _, callback)
    callback("Apply")
end
vim.lsp.util.apply_workspace_edit = function(edit)
    cross_edit = edit
end
vim.notify = function() end
rename.rename(reference_buf)
vim.lsp.get_clients, vim.ui.input, vim.ui.select = cross_old_clients, cross_old_input, cross_old_select
vim.lsp.util.apply_workspace_edit, vim.notify = cross_old_apply, cross_old_notify
H.assert_eq(
    cross_edit and vim.tbl_count(cross_edit.changes),
    2,
    "cross-file rename must edit the declaration and reference"
)
H.assert_eq(cross_edit.changes[vim.uri_from_fname(declaration_path)][1].newText, "instance_label")
H.assert_eq(cross_edit.changes[vim.uri_from_fname(reference_path)][1].newText, "instance_label")
vim.api.nvim_buf_delete(declaration_buf, { force = true })
vim.api.nvim_buf_delete(reference_buf, { force = true })

local resource_buf = vim.api.nvim_create_buf(true, false)
local resource_path = H.temp_root() .. "/main.tf"
vim.api.nvim_buf_set_name(resource_buf, resource_path)
vim.api.nvim_buf_set_lines(resource_buf, 0, -1, false, { 'resource "aws_instance" "app_server" {' })
vim.bo[resource_buf].filetype = "terraform"
vim.api.nvim_set_current_buf(resource_buf)
vim.api.nvim_win_set_cursor(0, { 1, 26 })
local resource_client = {
    name = "terraformls",
    offset_encoding = "utf-8",
    supports_method = function()
        return true
    end,
    request_sync = function(_, method)
        if method == "textDocument/definition" then
            return {
                result = {
                    {
                        targetUri = vim.uri_from_fname(resource_path),
                        targetSelectionRange = {
                            start = { line = 0, character = 0 },
                            ["end"] = { line = 0, character = 40 },
                        },
                    },
                },
            }
        end
        error("resource rename must stop before requesting references")
    end,
}
local old_get_clients, old_notify = vim.lsp.get_clients, vim.notify
local old_apply, old_input = vim.lsp.util.apply_workspace_edit, vim.ui.input
local applied, warning = false, nil
vim.lsp.get_clients = function()
    return { resource_client }
end
vim.lsp.util.apply_workspace_edit = function()
    applied = true
end
vim.ui.input = function()
    error("resource rename must not prompt for an edit")
end
vim.notify = function(message)
    warning = message
end
rename.rename(resource_buf)
vim.lsp.get_clients, vim.notify = old_get_clients, old_notify
vim.lsp.util.apply_workspace_edit, vim.ui.input = old_apply, old_input
H.assert_eq(applied, false, "resource rename must fail closed without moved-block support")
H.assert_eq(
    warning:find("resource/module renames are not enabled", 1, true) ~= nil,
    true,
    "resource rejection should explain the PoC limit"
)
vim.api.nvim_buf_delete(resource_buf, { force = true })
