local chart = require("plugins.lang.helm_chart")

-- nil 을 돌려주면 Neovim 기본 판정으로 넘어간다. chart 밖의 templates/*.yaml,
-- helmfile.yaml, Compose, GitLab CI 는 그대로 YAML 계열 파일타입을 얻는다.
local function helm_template(path)
    return chart.is_template(path) and "helm" or nil
end

local function helm_values(path)
    return chart.is_values(path) and "yaml.helm-values" or nil
end

vim.filetype.add({
    -- 일반 .gotmpl 과 helmfile.yaml.gotmpl 은 Helm chart 가 아니라 Go 템플릿이다.
    extension = {
        gotmpl = "gotmpl",
    },
    pattern = {
        [".*/templates/.*%.tpl"] = helm_template,
        [".*/templates/.*%.ya?ml"] = helm_template,
        [".*/values[^/]*%.ya?ml"] = helm_values,
    },
})

return {
    -- Helm chart/template 파일에 helm_ls LSP 를 붙이기 위해 등록한다.
    -- values 파일은 yaml.helm-values 로 분리해 일반 YAML 과 설정을 나눈다.
    {
        "neovim/nvim-lspconfig",
        opts = function(_, opts)
            opts.servers = opts.servers or {}
            opts.servers.helm_ls = {
                cmd = { "helm_ls", "serve" },
                filetypes = { "helm", "yaml.helm-values" },
                -- 파일타입 판별과 같은 Chart.yaml 을 root 로 써서 렌더 대상과 맞춘다.
                root_markers = { "Chart.yaml" },
            }
        end,
    },
    -- Helm template parser 를 treesitter 공통 설치 목록에 추가한다.
    {
        "nvim-treesitter/nvim-treesitter",
        opts = function(_, opts)
            opts.ensure_installed = opts.ensure_installed or {}
            vim.list_extend(opts.ensure_installed, { "helm" })
        end,
    },
    -- values 는 순수 YAML 이라 prettier 포맷 전후의 helm template 결과가 같다.
    -- 템플릿은 `name: {{ .Release.Name }}-app` 같은 일반적인 줄에서 prettier 가
    -- YAML 구문 오류로 종료하므로 formatter 를 연결하지 않는다.
    {
        "stevearc/conform.nvim",
        opts = function(_, opts)
            opts.formatters_by_ft = opts.formatters_by_ft or {}
            opts.formatters_by_ft["yaml.helm-values"] = { "prettier" }
        end,
    },
}
