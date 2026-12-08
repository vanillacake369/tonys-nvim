-- Neovim 기본 판정은 Compose 파일을 일반 yaml 로 둔다. Compose 서버와 스키마가
-- 붙도록 표준 파일 이름과 override 변형(compose.prod.yaml 등)을 구분한다.
vim.filetype.add({
    pattern = {
        ["compose%.ya?ml"] = "yaml.docker-compose",
        ["compose[%.%-].*%.ya?ml"] = "yaml.docker-compose",
        ["docker%-compose%.ya?ml"] = "yaml.docker-compose",
        ["docker%-compose[%.%-].*%.ya?ml"] = "yaml.docker-compose",
    },
})

return {
    -- Dockerfile와 docker-compose YAML LSP를 공통 서버 목록에 등록한다.
    {
        "neovim/nvim-lspconfig",
        opts = function(_, opts)
            opts.servers = opts.servers or {}
            opts.servers.dockerls = {
                cmd = { "docker-langserver", "--stdio" },
                filetypes = { "dockerfile" },
            }
            opts.servers.docker_compose_language_service = {
                cmd = { "docker-compose-langserver", "--stdio" },
                filetypes = { "yaml.docker-compose" },
            }
        end,
    },
    -- Dockerfile parser 를 treesitter 공통 설치 목록에 추가한다.
    {
        "nvim-treesitter/nvim-treesitter",
        opts = function(_, opts)
            opts.ensure_installed = opts.ensure_installed or {}
            vim.list_extend(opts.ensure_installed, { "dockerfile" })
        end,
    },
    -- Dockerfile lint 는 hadolint 로 nvim-lint 에 연결한다.
    {
        "mfussenegger/nvim-lint",
        opts = function(_, opts)
            opts.linters_by_ft = opts.linters_by_ft or {}
            opts.linters_by_ft.dockerfile = { "hadolint" }
        end,
    },
}
