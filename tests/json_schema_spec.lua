local H = require("tests.helpers")

-- GIVEN: 로컬 SchemaStore 카탈로그.
local catalog = { { name = "package.json", fileMatch = { "package.json" }, url = "file:///schemas/package.json" } }
local original = package.loaded.schemastore
package.loaded.schemastore = {
    json = {
        schemas = function()
            return catalog
        end,
    },
}

-- WHEN
local opts = {}
require("plugins.lang.web")[1].opts(nil, opts)
package.loaded.schemastore = original

-- THEN: jsonls 는 JSON/JSONC 에서 카탈로그로 검증·완성한다.
local jsonls = opts.servers.jsonls
H.assert_eq(jsonls.filetypes, { "json", "jsonc" }, "jsonls filetypes")
H.assert_eq(jsonls.settings.json.schemas, catalog, "jsonls should use the SchemaStore catalog")
H.assert_eq(jsonls.settings.json.validate, { enable = true }, "jsonls validation should be enabled explicitly")
