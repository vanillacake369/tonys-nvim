local H = require("tests.helpers")
local terraform_spec = dofile("lua/plugins/lang/terraform.lua")
local opts = {}
terraform_spec[1].opts({}, opts)

local on_attach = opts.servers.terraformls.on_attach
H.assert_eq(type(on_attach), "function", "terraformls must override the plugin's incompatible codelens callback")

local codelens = vim.lsp.codelens
local original_enable = codelens.enable
local original_refresh = codelens.refresh
local bufnr = vim.api.nvim_create_buf(true, false)
local refresh_count = 0
codelens.refresh = function(options)
    H.assert_eq(options, { bufnr = bufnr }, "fallback refresh should be scoped to the attached buffer")
    refresh_count = refresh_count + 1
end
codelens.enable = nil
local ok = pcall(on_attach, {}, bufnr)
H.assert_eq(ok, true, "Neovim without codelens.enable must still attach terraformls")
H.assert_eq(refresh_count, 1, "Neovim 0.11 should refresh Terraform codelens on attach")
local refresh_events = {}
for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ group = "TerraformLspCodeLens_buf_" .. bufnr, buffer = bufnr })) do
    refresh_events[autocmd.event] = true
end
H.assert_eq(refresh_events.BufEnter, true, "fallback should refresh on buffer enter")
H.assert_eq(refresh_events.CursorHold, true, "fallback should refresh while idle")
H.assert_eq(refresh_events.InsertLeave, true, "fallback should refresh after edits")

local enabled, enabled_opts
codelens.enable = function(value, options)
    enabled, enabled_opts = value, options
end
on_attach({}, 12)
H.assert_eq(enabled, true, "newer Neovim should keep automatic Terraform codelens")
H.assert_eq(enabled_opts, { bufnr = 12 }, "codelens should be enabled for the attached buffer")
codelens.enable, codelens.refresh = nil, nil
ok = pcall(on_attach, {}, 999)
H.assert_eq(ok, true, "missing code lens APIs should not break terraformls attachment")
codelens.enable, codelens.refresh = original_enable, original_refresh
vim.api.nvim_buf_delete(bufnr, { force = true })
