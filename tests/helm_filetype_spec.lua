local H = require("tests.helpers")
require("plugins.lang.helm")
require("plugins.lang.docker")
local original_schemastore = package.loaded.schemastore
package.loaded.schemastore = package.loaded.schemastore
    or { yaml = {
        schemas = function()
            return {}
        end,
    } }
require("plugins.lang.yaml")
package.loaded.schemastore = original_schemastore
local chart = require("plugins.lang.helm_chart")

-- GIVEN: chart, 중첩 chart, Chart.yml 만 있는 디렉터리, chart 밖 파일.
local root = vim.uv.fs_realpath(H.temp_root())
local function file(relative)
    return H.write(root .. "/" .. relative, { "a: 1" })
end

file("app/Chart.yaml")
file("app/charts/child/Chart.yaml")
file("legacy/Chart.yml")

local cases = {
    -- chart root 의 templates 하위와 root values 만 Helm 으로 본다.
    { "app/templates/deployment.yaml", "helm", "app" },
    { "app/templates/nested/configmap.yml", "helm", "app" },
    { "app/templates/_helpers.tpl", "helm", "app" },
    { "app/values.yaml", "yaml.helm-values", "app" },
    { "app/values.yml", "yaml.helm-values", "app" },
    { "app/values-prod.yaml", "yaml.helm-values", "app" },
    { "app/values-prod.yml", "yaml.helm-values", "app" },
    { "app/Chart.yaml", "yaml", "app" },
    { "app/files/config.yaml", "yaml", "app" },
    { "app/files/values.yaml", "yaml", "app" },
    { "app/files/templates/extra.yaml", "yaml", "app" },
    -- 중첩 chart 는 가장 가까운 Chart.yaml 이 root 다.
    { "app/charts/child/templates/service.yaml", "helm", "app/charts/child" },
    { "app/charts/child/values.yaml", "yaml.helm-values", "app/charts/child" },
    -- Chart.yml 은 Helm 이 chart 로 인정하지 않는다.
    { "legacy/Chart.yml", "yaml" },
    { "legacy/templates/deployment.yaml", "yaml" },
    { "legacy/values.yaml", "yaml" },
    -- chart 밖의 일반 YAML 과 Go 템플릿.
    { "plain/templates/deployment.yaml", "yaml" },
    { "plain/values.yaml", "yaml" },
    { "plain/helmfile.yaml", "yaml" },
    { "plain/helmfile.yaml.gotmpl", "gotmpl" },
    { "plain/main.gotmpl", "gotmpl" },
    { "plain/docker-compose.yaml", "yaml.docker-compose" },
    { "plain/compose.yml", "yaml.docker-compose" },
    { "plain/compose.prod.yaml", "yaml.docker-compose" },
    { "plain/composer.yaml", "yaml" },
    { "plain/.gitlab-ci.yml", "yaml.gitlab" },
    { "plain/.gitlab-ci.deploy.yml", "yaml.gitlab" },
}

-- WHEN/THEN: 파일타입과 chart root 가 같은 chart 를 가리킨다.
for _, case in ipairs(cases) do
    local path = file(case[1])
    H.assert_eq(vim.filetype.match({ filename = path }), case[2], "filetype of " .. case[1])
    H.assert_eq(chart.root(path), case[3] and (root .. "/" .. case[3]) or nil, "chart root of " .. case[1])
    -- helm_ls 가 쓰는 root marker 와 같은 root 여야 렌더 대상이 어긋나지 않는다.
    H.assert_eq(vim.fs.root(path, "Chart.yaml"), chart.root(path), "helm_ls root of " .. case[1])
end

-- chart 밖 .tpl 은 이 설정이 판정하지 않고 Neovim 기본 판정을 따른다.
local outside_tpl = file("plain/templates/page.tpl")
H.assert_eq(vim.filetype.match({ filename = outside_tpl }) ~= "helm", true, "tpl outside a chart is not Helm")

-- helm_ls 는 Helm 파일타입에만 붙고 root marker 는 Chart.yaml 하나다.
local specs = require("plugins.lang.helm")
local opts = {}
specs[1].opts(nil, opts)
H.assert_eq(opts.servers.helm_ls.filetypes, { "helm", "yaml.helm-values" }, "helm_ls filetypes")
H.assert_eq(opts.servers.helm_ls.root_markers, { "Chart.yaml" }, "helm_ls root marker")

-- 템플릿에는 렌더 결과를 보존한다고 검증된 formatter 가 없으므로 연결하지 않는다.
local format_opts = {}
specs[3].opts(nil, format_opts)
H.assert_eq(format_opts.formatters_by_ft.helm, nil, "Helm templates must not be formatted by a YAML formatter")
H.assert_eq(format_opts.formatters_by_ft["yaml.helm-values"], { "prettier" }, "Helm values keep the YAML formatter")

vim.fn.delete(root, "rf")
