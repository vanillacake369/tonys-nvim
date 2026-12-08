-- Helm chart 판별 helper. 파일타입, helm_ls root, 렌더 대상이 같은 기준을 쓰도록
-- 한 곳에서 계산한다. Helm 은 Chart.yaml 만 chart 로 인정하고 Chart.yml 은 거부한다.
local M = {}

-- 가장 가까운 Chart.yaml 의 디렉터리를 chart root 로 본다. 중첩 chart 는 자기 root 를 쓴다.
function M.root(path)
    if not path or path == "" then
        return nil
    end
    return vim.fs.root(vim.fs.normalize(path), "Chart.yaml")
end

local function relative_to_root(path)
    local root = M.root(path)
    if not root then
        return nil
    end
    return vim.fs.normalize(path):sub(#root + 2)
end

-- chart root 의 templates/ 하위 YAML 과 tpl 만 Helm 템플릿이다.
function M.is_template(path)
    local relative = relative_to_root(path)
    if not relative or not relative:match("^templates/") then
        return false
    end
    return relative:match("%.ya?ml$") ~= nil or relative:match("%.tpl$") ~= nil
end

-- chart root 바로 아래의 values.yaml, values-*.yaml 과 .yml 변형만 values 로 본다.
function M.is_values(path)
    local relative = relative_to_root(path)
    if not relative then
        return false
    end
    return relative:match("^values%.ya?ml$") ~= nil or relative:match("^values%-[^/]+%.ya?ml$") ~= nil
end

return M
