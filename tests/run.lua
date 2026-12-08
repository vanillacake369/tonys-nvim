-- GIVEN
local specs = {
    "tests/conventions_spec.lua",
    "tests/change_ranges_spec.lua",
    "tests/change_scoped_format_spec.lua",
    "tests/change_scoped_lint_spec.lua",
    "tests/terraform_lsp_compat_spec.lua",
    "tests/terraform_rename_spec.lua",
    "tests/mybatis_spec.lua",
    "tests/lsp_refactor_spec.lua",
    "tests/helm_filetype_spec.lua",
    "tests/json_schema_spec.lua",
    "tests/doc_lsp_spec.lua",
    "tests/java_imports_spec.lua",
    "tests/code_runner_spec.lua",
    "tests/lsp_inspect_spec.lua",
    "tests/paste_img_fallback_spec.lua",
    "tests/debugger_spec.lua",
    "tests/jvm_gradle_command_spec.lua",
    "tests/jvm_gradle_project_spec.lua",
    "tests/jvm_gradle_discovery_spec.lua",
    "tests/jvm_gradle_picker_preview_spec.lua",
    "tests/jvm_gradle_cursor_spec.lua",
    "tests/jvm_gradle_session_spec.lua",
}

local failures = {}

-- WHEN
for _, spec in ipairs(specs) do
    local ok, err = pcall(dofile, spec)
    if not ok then
        table.insert(failures, spec .. "\n" .. tostring(err))
    end
end

-- THEN
if #failures > 0 then
    vim.api.nvim_err_writeln(table.concat(failures, "\n\n"))
    vim.cmd("cquit 1")
end

print("tests ok")
