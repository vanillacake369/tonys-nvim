local H = require("tests.helpers")

local original_rules = package.loaded["config.conventions_local"]
local original_conventions = package.loaded["config.conventions"]
package.loaded["config.conventions_local"] = {
    {
        name = "vpplab",
        roots = { "~/dev/vpp-*" },
        module = "tests.vpplab_conventions_pack",
    },
    {
        name = "vpplab-tools",
        markers = { ".vpplab-convention" },
        module = "tests.marker_conventions_pack",
    },
}
package.loaded["tests.marker_conventions_pack"] = { formatters_by_ft = { go = { "goimports" } } }
package.loaded["tests.vpplab_conventions_pack"] = {
    formatters_by_ft = { go = { "vpp-goimports" } },
    linters_by_ft = { go = { "vpp-golangci" } },
    policy = { format_on_save = false, by_ft = { go = { changed_range_format = true } } },
}
package.loaded["config.conventions"] = nil

local conventions = require("config.conventions")
local marker_root = H.temp_root()
H.write(marker_root .. "/.vpplab-convention", {})
local marker_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(marker_buf, marker_root .. "/main.go")
H.assert_eq(conventions.match(marker_buf).name, "vpplab-tools", "marker-only repositories should keep tool selection")
H.assert_eq(conventions.policy(marker_buf, "go"), {}, "marker-only repositories should not get VPP save policy")
vim.api.nvim_buf_delete(marker_buf, { force = true })
local repo_file = vim.uv.os_homedir() .. "/dev/vpp-example/src/main.go"
vim.api.nvim_buf_set_name(0, repo_file)
H.assert_eq(conventions.match(0).name, "vpplab", "repo root rule should match files below the root")
H.assert_eq(
    conventions.policy(0, "go"),
    { format_on_save = false, changed_range_format = true },
    "repo policy should merge shared and filetype-specific options"
)
vim.api.nvim_buf_set_name(0, vim.uv.os_homedir() .. "/dev/vpp-literal-$HOME/$HOME.go")
H.assert_eq(
    conventions.match(0).name,
    "vpplab",
    "environment-like filename text should not be expanded while matching convention roots"
)
vim.api.nvim_buf_set_name(0, repo_file)
H.assert_eq(
    conventions.formatters(0, "go", { "goimports" }),
    { "vpp-goimports" },
    "repo formatter should override the fallback"
)
H.assert_eq(
    conventions.linters(0, "go", { "golangcilint" }),
    { "vpp-golangci" },
    "repo linter should override the fallback"
)
package.loaded["tests.vpplab_conventions_pack"].setup = function()
    error("optional tool setup failure")
end
local original_notify = vim.notify
vim.notify = function() end
package.loaded["config.conventions"] = nil
conventions = require("config.conventions")
H.assert_eq(
    conventions.formatters(0, "go", { "goimports" }),
    { "goimports" },
    "a failed tool registration should keep its formatter fallback"
)
H.assert_eq(
    conventions.policy(0, "go"),
    { format_on_save = false, changed_range_format = true },
    "declarative policy should survive optional tool setup failures"
)
vim.wait(10)
vim.notify = original_notify

vim.api.nvim_buf_set_name(0, vim.uv.os_homedir() .. "/dev/other-repo/src/main.go")
H.assert_eq(conventions.match(0), nil, "repo root rule should not match neighboring repositories")
H.assert_eq(conventions.policy(0, "go"), {}, "non-VPP paths should not receive a policy")
H.assert_eq(
    conventions.formatters(0, "go", { "goimports" }),
    { "goimports" },
    "outside formatter should keep the fallback"
)
H.assert_eq(
    conventions.linters(0, "go", { "golangcilint" }),
    { "golangcilint" },
    "outside linter should keep the fallback"
)

vim.api.nvim_buf_set_name(0, "")
package.loaded["config.conventions_local"] = original_rules
package.loaded["config.conventions"] = original_conventions
package.loaded["tests.vpplab_conventions_pack"] = nil
package.loaded["tests.marker_conventions_pack"] = nil
