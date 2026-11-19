local M = {}

local function policy_for(bufnr)
    local filetype = vim.bo[bufnr or 0].filetype
    return require("config.conventions").policy(bufnr or 0, filetype)
end

function M.format_on_save(bufnr, default_options)
    if policy_for(bufnr).format_on_save == false then
        return nil
    end
    return default_options
end

function M.should_format_rust(bufnr)
    return policy_for(bufnr).format_on_save ~= false
end

function M.should_format_changed(bufnr)
    return policy_for(bufnr).changed_range_format == true
end

function M.should_run_lsp_save_actions(bufnr)
    return policy_for(bufnr).lsp_save_actions ~= false
end

function M.run_lsp_will_save(bufnr, clients)
    local params = {
        textDocument = { uri = vim.uri_from_bufnr(bufnr) },
        reason = vim.lsp.protocol.TextDocumentSaveReason.Manual,
    }
    local allow_edits = M.should_run_lsp_save_actions(bufnr)
    for _, client in ipairs(clients) do
        if client:supports_method("textDocument/willSave", bufnr) then
            client:notify("textDocument/willSave", params, bufnr)
        end
        if allow_edits and client:supports_method("textDocument/willSaveWaitUntil", bufnr) then
            local response = client:request_sync("textDocument/willSaveWaitUntil", params, 1000, bufnr)
            if response and response.result then
                vim.lsp.util.apply_text_edits(response.result, bufnr, client.offset_encoding)
            end
        end
    end
end

function M.setup_lsp_save_handler(bufnr)
    -- Replace Neovim's core callback with a buffer-local policy-aware equivalent.
    -- Resolve convention from the current name at every write to handle :saveas.
    for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ event = "BufWritePre", buffer = bufnr })) do
        if autocmd.desc == "vim.lsp: textDocument/willSave" then
            vim.api.nvim_del_autocmd(autocmd.id)
        end
    end

    local group = vim.api.nvim_create_augroup("VppLspSavePolicy_buf" .. bufnr, { clear = true })
    vim.api.nvim_create_autocmd("BufWritePre", {
        group = group,
        buffer = bufnr,
        desc = "Convention-aware LSP save handler",
        callback = function(args)
            M.run_lsp_will_save(args.buf, vim.lsp.get_clients({ bufnr = args.buf }))
        end,
    })
end

return M
