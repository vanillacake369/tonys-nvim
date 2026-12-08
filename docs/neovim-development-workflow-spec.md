# Neovim Development Workflow Spec

| 항목 | 값 |
|---|---|
| 작성일 | 2026-12-08 |
| 기준 리비전 | `35df5ca33d379e4dce23f9ceb6541b28e36ae5ee` |
| 상태 | 일부 구현 (아래 Implementation Status) |
| 적용 환경 | Neovim 0.11+, Nix와 PATH 기반 설치 |

## Goal

코드 편집 중에는 현재 버퍼가 지원하는 작업을 찾고, 실행할 때는 대상 프로젝트와 범위를
확인하고, 실패하면 해당 파일과 줄로 이동할 수 있게 한다. 첫 구현은 리팩터링·계층 탐색과
YAML/Helm 파일타입·JSON 스키마로 잡는다. 이후 인프라 검증과 테스트 실행을 기존 러너에
연결하고, 여러 프로젝트를 함께 열었을 때 실행과 편집이 올바른 root에 귀속되는지 검증한다.

## Requirements

| ID | 사용 흐름과 수용 기준 |
|---|---|
| M1 | 개발자가 `gra`에서 일반 코드 액션을 사용하고, 별도 진입점에서 리팩터링·코드 생성·계층 탐색을 찾을 수 있다. Java fixture에서 Extract Variable/Constant/Method, Inline Variable, Getter/Setter를 확인한다. Go fixture에서 Extract Variable을 확인한다. 서버가 해당 위치에서 지원하는 Introduce 계열도 목록에 표시한다. Incoming/Outgoing, Supertype/Subtype 결과에서 대상 위치로 이동한다. 취소와 미지원 위치에서 파일이 바뀌지 않는다. |
| M2 | 파일의 경로와 문맥에 맞는 LSP가 붙는다. JSON/JSONC는 스키마 완성·진단, Markdown은 문서 간 링크, XML은 XSD 진단·완성을 확인한다. Helm values와 차트 템플릿은 일반 YAML·Go 템플릿과 구분한다. Java 저장은 호스트의 기본/프로젝트 정책을 따르고 명시적 import 정리는 한 번 실행된다. Spring Boot LS는 프로젝트 고유 property 완성과 기존 JDTLS 회귀 여부로 채택을 결정한다. |
| M3 | 현재 chart 또는 overlay를 Overseer 작업으로 렌더해 작업 출력에서 확인한다. Kubeconform, Actionlint, Compose, Terraform Validate도 Overseer 작업으로 실행하고 결과는 작업 출력과 quickfix에서 본다. Terraform Test는 mock provider fixture에서 같은 결과를 낸다. NixOS·Home Manager·Darwin 옵션은 선택한 flake output에서 제안된다. |
| M4 | 기존 Run/Build·Test·Debug 그룹에서 실행 범위를 식별할 수 있다. JVM은 Gradle 모듈·테스트 필터를 보존한 채 재실행하고, Go/Python/Rust는 기존 Neotest 어댑터의 결과를 본다. HTTP 요청·응답은 로컬 fixture로 검증한다. Coverage는 한 언어에서 보고서와 표시를 대조하고, SQL은 명시적 연결을 사용하는 CLI 작업으로 효용을 검토한다. |
| M5 | Go의 여러 파일로 구성된 패키지에서 launch/test breakpoint가 걸리고, 같은 패키지로 Race·Benchmark·Profile을 실행할 수 있다. Rust의 Macro/HIR/MIR은 기존 명령을 통해 보고, Assembly는 선택한 빌드 타깃을 기준으로 출력한다. C/C++은 프로젝트 포맷·Tidy 설정과 compilation database 경로를 적용한다. Sanitizer·Memory Layout은 검증 가능한 예제 타깃에서 도입을 검토한다. |
| M6 | 현재 버퍼에서 붙은 LSP와 root, 지원 메서드를 확인한다. 두 프로젝트를 번갈아 실행해 클라이언트·진단·toolchain이 각자 올바른 대상에 귀속됨을 증명한다. 미리보기 가능한 refactor의 diff와 실제 적용 결과가 일치한다. Structural Search/Replace와 Postfix는 반복 사용 사례를 기준으로 채택을 결정한다. |

## Repository Conventions

- 기존 [Host Convention Routing Spec](host-convention-routing-spec.md)과 같은 `docs/*-spec.md`에
  요구사항·설계·검증을 기록한다. 구현 이후 실제 동작은 Lua 설정에서 확인한다.
- 언어별 파일타입, 서버, formatter, linter, adapter는 `lua/plugins/lang/`에 둔다.
  `lua/plugins/core/`는 공통 LSP·DAP·Conform·lint·runner의 연결을 담당한다. 새 언어 spec은
  기존 `lua/config/lazy.lua` 목록에 등록한다. [Repository README](../README.md#extension-rules)
- 새 키맵은 `desc`를 포함해 `lua/config/keymaps.lua`에 선언하고, 플러그인은
  `keymaps.bind(...)`로 가져온다. 의도 설명은 구현 주변의 한국어 `--` 주석으로 작성한다.
  [Config Layer](../lua/config/README.md#design-rules)
- Java 포맷과 저장 정책은 `config.conventions`와 `config.save_policy`를 사용한다. 프로젝트
  규칙 검증은 합성 local-profile fixture를 사용한다. 설치 경로는 Nix provider/PATH 관례를
  따른다. [Host Convention Routing](host-convention-routing-spec.md) · [Runtime Notes](../README.md#runtime-notes)

## Design

공통 접점은 입력과 대상을 선택하고 결과를 보여 준다. 서버가 코드 액션·계층 탐색을,
Overseer가 작업 프로세스를, Gradle/Neotest가 테스트 실행을, DAP가 디버그 세션을 담당한다.
현재 상태에서 언어 명령만 추가하는 안은 변경량이 작고 프로젝트 선택·재실행 문제가 남는다.
공통 실행 엔진을 만드는 안은 환경·취소·실행 상태를 다시 관리해야 한다. 기존 소유권에
맞춰 사용자 진입점과 root 전달만 보완하는 안을 선택한다.

| 단계 | 변경 후보와 책임 | 동작 계약 |
|---|---|---|
| 기준선 | `tests/mybatis_spec.lua` | `java_mybatis.lua`가 등록한 정의 처리기를 검증한다. mapper method는 XML 점프를 호출하고, 반환형·중첩 DTO와 비 mapper는 Java LSP 경로를 선택한다. 실패 중인 공통 LSP helper 호출을 교체하고 `just check`를 다시 실행한다. |
| M1 | `core/lsp.lua`, `config/keymaps.lua` | `gra`와 `grt`의 기존 동작을 계약에 포함한다. 첫 키맵 후보는 `<leader>cr` Refactor, `<leader>cg` Generate, `grh` Hierarchy다. 새 액션은 Neovim 기본 목록부터 시작한다. 리팩터링은 `refactor` 계열에서 문자/줄 Visual 선택, Normal의 기존 표현식 범위, 커서 위치 순으로 사용한다. 블록 선택에서는 연속 범위를 다시 선택하도록 안내한다. 생성은 `source.generate` 계열에서 검증한 종류를 쓴다. `context.only`로 요청하고 기본 UI의 계층형 응답 필터, resolve·command를 사용한다. Hierarchy는 현재 지원 메서드 확인 후 Neovim 기본 호출을 쓴다. |
| M2a | `lang/helm.lua`, `lang/go.lua` 검증, `lang/web.lua` | 가장 가까운 `Chart.yaml`을 기준으로 차트 root의 `templates/` 하위와 root의 `values.yaml`·`values-*.yaml` 및 `.yml` 변형을 판별한다. `Chart.yml`, 일반 `templates/*.yaml`, `helmfile.yaml`은 YAML이다. 일반 `.gotmpl`과 `helmfile.yaml.gotmpl`은 Go 템플릿이다. 차트 외부 `.tpl`은 기본 판정을 사용한다. 파일타입, `helm_ls` 부착, 렌더 root가 같은 chart를 가리켜야 한다. Helm formatter는 포맷 후 렌더 결과가 일치하는 fixture로 검증한다. JSON은 `jsonls.settings.json.schemas`에 기존 카탈로그를 연결한다. |
| M2b | `lang/markdown.lua`, `lang/xml.lua`, `config/lazy.lua`, `lang/java.lua` 및 저장 정책 spec | Marksman과 LemMinX는 실행 파일이 있는 환경에서 설정을 등록한다. LemMinX의 `gd`는 일반 XML에서 사용하고 MyBatis handler가 처리한 mapper는 그 결과를 사용한다. 명시적 Java import 정리는 pin된 `nvim-jdtls`의 `organize_imports`를 검증해 연결한다. `BufWritePre`에서 JDTLS import 호출 횟수는 0을 기대하며 기본/프로젝트 formatter의 실제 diff를 확인한다. Spring Boot LS 실험은 `application*.{yml,yaml,properties}`에서 프로젝트 고유 property를 확인하고 Java 동시 attach는 결과를 보고 평가한다. |
| M3a | `core/code-runner.lua`, `lang/helm.lua`, 관련 언어 spec 및 필요한 진단 연결 | 도구별 Overseer 템플릿으로 둔다. `argv`/`cwd` 및 종료 코드가 직접 CLI와 일치해야 한다. 대상 root는 현재 버퍼에서 찾고 디스크의 입력을 읽는다. 전용 preview 버퍼, values 선택 UI, 도구별 진단 연결은 범위 밖이다. |
| M3b | `lang/nix.lua`, `lang/terraform.lua` 및 Overseer 템플릿 | Nix options는 신뢰하는 프로젝트의 명시적 flake output을 사용하고 다른 root의 설정을 공유하지 않는다. 옵션 평가 실패 시 기본 언어 지원을 확인한다. Terraform Validate는 준비된 모듈에서 명시적으로 실행하고 provider 초기화가 필요하면 상태를 표시한다. Test는 mock provider fixture에서 검증하며 실 provider 실행은 사용자의 명시적 작업 선택을 따른다. |
| M4 | `core/code-runner.lua`, `core/test.lua`, `core/debugger.lua`, `config/keymaps.lua`, 기존 HTTP spec | `<leader>r`, `<leader>t`, `<leader>d`의 역할을 사용한다. Build는 pin된 `overseer.run_task`에 `BUILD` 태그와 `first = false`를 전달해 여러 후보가 나오면 고르게 한다. 프로젝트 범위는 현재 버퍼에서 찾는다. Quick Action과 Restart Last의 죽은 바인딩·lazy command는 정리하고 작업 액션/재시작은 `OverseerTaskAction`에서 고른다. JVM Run Last·watch·stop은 root와 실행 대상 기준으로 기록/선택한다. Neotest는 기존 어댑터 흐름을 사용한다. Go Coverage는 보고서 경로와 파일 매핑을 검증한 뒤 표시를 추가한다. SQL 후보는 로컬 테스트 DB에 대해 읽기 전용 연결로 검증한다. |
| M5 | `lang/go.lua`, `lang/rust.lua`, `lang/c_cpp.lua`, `core/code-runner.lua` | Go `program`은 현재 패키지 디렉터리를 사용하고 대상 모듈/패키지에서 실행 경로를 결정한다. Rust는 pin된 `RustLsp`의 Macro/HIR/MIR을 사용한다. Assembly는 선택한 crate·profile의 명시적 작업으로 평가한다. C/C++은 clangd 기본 탐색과 `.clangd`를 먼저 검증한다. 컴파일 DB를 못 찾는 build dir만 프로젝트 설정으로 보완한다. Tidy와 Sanitizer는 명시적 실행에서 실제 컴파일 타깃을 사용한다. |
| M6 | `core/lsp.lua`, `core/search-replace.lua`, `core/auto-complete.lua`, `config/keymaps.lua`, 언어별 spec | Inspector는 현재 부착 client·root·메서드를 읽는다. Refactor preview는 `WorkspaceEdit`을 얻을 수 있고 client의 offset encoding과 수정 중인 대상 버퍼 내용을 기준으로 실제 적용과 일치하는 경우에 제공한다. Preview에서 적용 전까지 원본을 보존하고 `changedtick`이 바뀌면 편집을 다시 요청한다. 조건을 만족하지 못하는 경우 기본 액션 목록을 사용한다. Structural Replace는 검색 위치와 편집 결과를 한 사례에서 대조한다. Postfix는 기존 Blink/snippets에서 반복 패턴의 전후 결과를 검증한다. |

표의 `core/`, `lang/`, `config/`는 각각 `lua/plugins/core/`, `lua/plugins/lang/`, `lua/config/`를 뜻한다.
테스트는 기존 `tests/run.lua`에 연결한다. 새 도구의 OS별 패키징이 필요하면 사용 중인 환경의
공급 설정에서 검증한다. 플러그인이 추가되는 단계는 해당 변경의 lock을 함께 검증한다.

Gradle DAP fallback은 M4에서 수정한다. 현재 고정 포트 `5005`에서 이미 열린 listener에 바로
attach하고, 테스트 정지는 추적 중인 terminal 전부를 대상으로 한다. fallback은 고정 포트를
유지한 채 한 번에 한 실행만 점유하도록 하고, 시작 전에 포트가 사용 중이면 상태만 표시한다.
실행이 시작된 뒤에는 해당 root·실행 ID의 Gradle 준비 신호와 살아 있는 작업을 확인한 후
attach한다. 취소나 종료 뒤 도착한 준비 신호는 무시한다. 별도 JVM 수동 attach는 기존 DAP
설정으로 사용한다. [Gradle session 구현](../lua/plugins/core/test.lua)

인프라 작업은 다음 입력과 완료 신호를 사용한다. 도구가 없거나 지원하지 않는 경로에서 실행을
요청하면 필요한 실행 파일 또는 입력을 상태에 표시한다.

| 작업 | 대상과 명령 | 결과 |
|---|---|---|
| Helm / Kustomize | 선택한 chart에서 `helm template <release> <chart>`를 실행한다. Kustomize는 선택한 overlay에 `kustomize build <overlay>`를 실행한다. | stdout과 stderr를 작업 출력에 둔다. |
| Kubeconform / Actionlint | Kubeconform은 현재 파일을 받는다. Actionlint는 `.github/workflows/`의 대상 파일로 실행한다. | 결과는 작업 출력에 두고 기본 errorformat이 읽는 위치만 quickfix에 연결한다. |
| Compose / Terraform | Compose는 선택한 파일에 `docker compose -f <file> config --quiet`, Terraform은 선택한 module root에서 `terraform validate`을 실행한다. Terraform Test는 별도 작업이다. | 결과는 작업 출력에 남긴다. |

### 결정 근거와 반례

| 확인한 근거 | 설계에 반영한 결정 |
|---|---|
| 공통 LSP는 키맵과 저장 이벤트를 연결하고 Java의 시작·workspace는 언어 spec이 관리한다. MyBatis는 Java/XML 정의 처리기를 따로 등록한다. | 리팩터링 메뉴는 공통 LSP에, Java import와 lifecycle은 언어 spec에 둔다. XML 서버 추가 시 MyBatis·일반 XML `gd`를 양쪽에서 확인한다. [LSP](../lua/plugins/core/lsp.lua) · [Java](../lua/plugins/lang/java.lua) · [MyBatis](../lua/plugins/lang/java_mybatis.lua) |
| Go 실서버가 `refactor.extract.variable`을 반환했다. JDTLS 생 RPC는 `refactor.extract`를 요청해도 일반 `refactor`와 `refactor.introduce.parameter`를 함께 반환했다. Inline과 Getter/Setter도 확인했다. | 서버의 kind 필터만으로는 목록을 좁힐 수 없어 클라이언트의 계층형 필터가 필요하다. Neovim 및 pin된 `tiny-code-action` 구현에 해당 필터가 있다. [Neovim v0.11.6](https://github.com/neovim/neovim/blob/v0.11.6/runtime/lua/vim/lsp/buf.lua) · [tiny-code-action 고정 소스](https://github.com/rachartier/tiny-code-action.nvim/blob/91a9c32228e9a7761d241023d9ebb9d11d8fb10d/lua/tiny-code-action/init.lua) |
| JSON 설정을 즉시 구성하거나 client 시작 시 구성하는 두 방식 모두 실제 `jsonls`에서 로컬 스키마 진단·완성을 냈다. YAML 설정은 현재 카탈로그를 이미 읽는다. | M2는 기존 YAML과 같은 단순한 서버 설정으로 시작한다. JSON 부착 시 전달하는 전체 설정의 비용은 첫 JSON 작업에서 별도로 측정한다. [YAML 설정](../lua/plugins/lang/yaml.lua) · [SchemaStore 고정 소스](https://github.com/b0o/SchemaStore.nvim/blob/ec1b50c7fb9638e0a7b35e0182a54343b45f8d0d/lua/schemastore/init.lua) |
| Overseer pin `a93d9f6`에서 `OverseerBuild`·`OverseerQuickAction`은 제거됐고, `OverseerRestartLast`는 사용자 정의 예제다. 기준 리비전의 설정에는 세 명령이 남아 있었다. JVM Run Last는 Neotest만 호출하고 Go DAP는 `${file}`을 넘긴다. | M4에서 키맵과 lazy command를 실제 pin에 맞춘다. JVM 재실행·정지·DAP 준비는 실행 소유권을 확인하고, Go 패키지 대상 선택은 M5에서 수정한다. [Overseer 고정 변경 이력](https://github.com/stevearc/overseer.nvim/blob/a93d9f6d6defdac4bcd6d2c8ba988650e42e0a0e/CHANGELOG.md) · [Test bindings](../lua/config/keymaps.lua) · [JVM 경로](../lua/plugins/core/test.lua) · [Go DAP](../lua/plugins/lang/go.lua) |
| pin된 `tiny-code-action`에서 UTF-16 범위로 `가x`를 `가y`로 바꾸는 편집을 대조했다. Neovim 기본 적용은 기대 결과였고 preview 계산은 잘못된 바이트를 생성했다. 비현재 버퍼의 내용은 디스크에서 읽으며, 자동 preview에는 기본 500 ms resolve 대기 경로가 있다. | M1 신규 진입점은 기본 목록을 사용한다. M6에서 UTF-16, 수정된 다른 버퍼, 새 편집 뒤의 stale preview, resolve 대기 시간을 통과한 범위만 활성화한다. [Preview 편집 소스](https://github.com/rachartier/tiny-code-action.nvim/blob/91a9c32228e9a7761d241023d9ebb9d11d8fb10d/lua/tiny-code-action/edit.lua) · [Preview 해석 소스](https://github.com/rachartier/tiny-code-action.nvim/blob/91a9c32228e9a7761d241023d9ebb9d11d8fb10d/lua/tiny-code-action/base/previewer.lua) |
| Terraform Test는 테스트 정의에 따라 실제 apply를 실행할 수 있고, clangd는 기본적으로 상위 경로와 `build/`에서 compilation database를 찾는다. | 테스트 fixture에는 mock provider를 사용한다. clangd 검색으로 해결되는 경로를 fixture로 먼저 확인하고, 누락되는 경로에만 프로젝트 설정을 적용한다. [Terraform Test](https://developer.hashicorp.com/terraform/cli/commands/test) · [clangd configuration](https://clangd.llvm.org/config.html#compilationdatabase) |

## Verification

### 기준선과 이번 실행

- `just check`는 `main` 기준 exit 1이다. StyLua, Selene, JSON 검사를 거쳐 MyBatis spec에서
  `is_java_mapper_method_name`이 `nil`인 오류를 재현했다. Selene에는 미사용 Java import helper
  경고 1건이 있다. [justfile](../justfile) · [MyBatis spec](../tests/mybatis_spec.lua)
- 컨벤션, 변경 범위 포맷·lint, debugger, JVM Gradle command·project·cursor의 headless spec
  8개는 별도 실행에서 통과했다. [테스트 진입점](../tests/run.lua)
- headless 임시 fixture에서 chart 밖 `main.gotmpl=helm`, chart 안 `values-prod.yaml=yaml`을
  관찰했다. Go는 `gopls v0.24.0`의 실제 RPC로 extract 결과와 call/type capability를 확인했다.
  [Helm 파일타입](../lua/plugins/lang/helm.lua)
- 합성 차트를 `helm template`으로 렌더했다. `Chart.yaml`은 기대한 ConfigMap을 출력했고,
  `Chart.yml`만 둔 입력은 `Chart.yaml`이 없다는 오류로 종료했다. `nvim-lspconfig` lock의
  `helm_ls` root marker도 `Chart.yaml`이다. [고정 서버 설정](https://github.com/neovim/nvim-lspconfig/blob/3e8d598d3b5f8338a41699c436e5fa11d2666cf0/lsp/helm_ls.lua)
- Go fixture의 기본 코드 액션에서 필터 유무 각각 `Extract variable`을 실제 적용했다.
  파일 바이트가 일치했고, 양쪽 임시 프로젝트에서 `go test ./...`가 통과했다.
- Kustomize는 임시 overlay를 렌더했다. Terraform Validate는 올바른 모듈에서 exit 0,
  잘못된 모듈에서 exit 1과 `main.tf:1` 진단을 냈다. 새 편집기 작업 연결은 M3에서 검증한다.
- lock과 같은 `nvim-jdtls`·Blink을 넣은 headless Java fixture에서는 code-action capability가
  준비된 뒤 네이티브 `refactor.extract` 선택지에 Variable/Constant/Method가 보였다. 선택을
  취소하고 버퍼가 수정되지 않음을 확인했다. Gradle workspace와 edit 적용은 M1에서 검증한다.
- SchemaStore pin `ec1b50c`의 Lua 소스를 임시 경로에 펼쳤다. `jsonls`에 catalog의
  `package.json` 항목을 매핑하고 네트워크 의존을 제거하기 위해 로컬 schema URL을 사용했다.
  즉시 구성과 `before_init` 양쪽에서 잘못된 `name` 타입 진단과 `version` completion을 확인했다.
- 실제 로컬 `nvim-lspconfig`와 `SchemaStore.nvim` 체크아웃은 lock과 달라, 고정 소스 검증은
  lock의 Git object에서 읽었다. 전체 설정 설치 smoke는 같은 pin을 사용해 따로 실행해야 한다.
  [lazy-lock.json](../lazy-lock.json)
- pin된 Overseer를 단독 로드해 `OverseerRun`·`OverseerTaskAction`의 등록과 세 구 명령의
  미등록을 확인했다. `BUILD` 템플릿 두 개에서 `first = false`는 선택지를 표시했고 취소 시
  템플릿 builder가 실행되지 않았다.

Marksman, LemMinX, Spring Boot LS, nixd, Docker, Kubeconform, Actionlint, Delve,
Clang 도구의 실제 동작과 전체 설정의 macOS/Linux 교차 실행은 **NOT_RUN**이다. 로컬 정적
검토와 합성 fixture 결과는 위 관찰 범위에 적용한다.

### 성능 검증

macOS arm64, Neovim 0.11.6에서 현재 YAML 카탈로그 참조가 끝난 뒤 `jsonls` 설정을 등록하고
조회하는 구간을 비교했다. 각 실행은 `nvim --headless -u NONE -i NONE` 새 프로세스로 실행했다.
세 방식을 번갈아 수행하고 앞 2회씩을 제외해 각각 30개를 집계했다.

| 등록 방식 | p50 | p95 | 등록 시 JSON 카탈로그 |
|---|---:|---:|---|
| 기존처럼 JSON 카탈로그 설정 없음 | 0.050 ms | 0.081 ms | 없음 |
| JSON 설정 즉시 구성 | 0.064 ms | 0.086 ms | 1,501개, 설정 JSON 약 445 kB |
| JSON client 시작까지 구성 지연 | 0.058 ms | 0.075 ms | client 시작 시 구성 |

이 실험으로 관찰한 등록 비용 차이는 0.1 ms 미만이다. JSON 서버 프로세스 초기화, 전체 설정
전송, schema 접근, UI completion 시간은 별도 측정 항목이다. 해당 결과는 **UNRESOLVED**다.

| 사용 시나리오 | BEFORE → AFTER 비교 신호 | 정확성 대조 |
|---|---|---|
| 빈 버퍼 시작, 첫 Go/Java/JSON 파일 | 편집 가능 시점, `LspAttach`, 첫 유효 completion, idle RSS와 client 수를 각각 기록한다. Java는 [기존 trace](../lua/plugins/lang/java_lsp_trace.lua)를 쓴다. | 같은 대상의 expected completion item, root, 서버 수와 초기화 성공을 확인한다. 새 스키마 기능 자체는 기존에 없으므로 동일 결과의 속도 개선으로 집계할 수 없다. |
| 리팩터링 메뉴와 Java 저장 | 키 입력 → 메뉴 조작 가능, 선택 → edit 적용, 저장 시작 → 파일 쓰기 완료. Preview가 있는 경우 첫 표시까지 걸린 시간과 resolve 횟수를 따로 잰다. | 같은 서버 액션의 diff, Java 반복 저장, 자동 import 요청 수, CLI 빌드·테스트와 대조한다. |
| Render/Validate, 테스트, 디버그 | 키 입력 → 첫 결과, 결과 확정, breakpoint 정지. 사용성은 입력 수와 터미널 전환 횟수도 기록한다. | 같은 CLI `argv/cwd`에서 렌더 결과, 종료 코드, 진단 위치, 실행한 테스트와 breakpoint 파일을 대조한다. |

실제 A/B는 같은 호스트와 OS/아키텍처, Neovim·plugin SHA·CLI, 입력·환경·캐시 조건을 고정한다.
프로세스/서버 cold와 warm을 구분하고, 동일 workload를 A/B 교대로 최소 30회 실행한다. p50/p95,
표본 수, 변동폭, 실패 수를 저장한다. 비교 전 제안 기준은 기존 경로의 p95 악화가 startup 5 ms,
편집·저장·명령 UI 20 ms, 또는 각 경로 기준선의 10% 중 큰 값과 A/A 반복 변동폭을 모두 넘으면
회귀 조사다. 영향을 받지 않아야 할 버퍼에 새 서버나 작업이 자동 시작되면 기능 회귀로 본다.
실행이 실패하거나 동등한 결과에 도달하지 않은 표본은 성능 결론에서 제외하고 원인을 기록한다.

## Implementation Order and Exit Criteria

| 단계 | 선행 | 출구 기준 | A · 기본 검증 |
|---|---|---|---|
| 0. 기준선 복구 | 현재 main | 기존 MyBatis routing 계약을 검증하고 `just check` exit 0 | mapper method·DTO·일반 Java/XML routing |
| 1. M1 리팩터링·계층 | 0 | Java/Go에서 normal entry point로 액션을 선택하고 기대 edit을 적용하거나 취소. 관계 선택 후 올바른 파일/줄로 이동 | Neovim 0.11의 Normal/Visual range, UTF-16, kind prefix, 다중 client, 미지원 위치, cancel |
| 2. M2a 파일타입·스키마 | 0 | chart 밖 YAML과 gotmpl, chart 안 템플릿·values, JSON/JSONC에서 실제 attach와 결과 확인 | 경로·중첩 chart·Helmfile·Compose·GitLab 매트릭스. JSON validate·completion |
| 3. M2b 문서·Java | 0, 2 | Markdown 링크와 XML schema 시나리오가 통과하고 기본/프로젝트 Java 저장과 명시적 import가 기대 diff를 냄 | 도구 없는 호스트, 두 Java 정책의 저장·수동 import·두 번째 저장, MyBatis 회귀. Spring은 별도 채택 판단 |
| 4. M3 인프라 | 2 | 렌더·검증 작업의 argv/cwd가 직접 CLI와 일치 | chart/overlay root, local flake·mock provider |
| 5. M4 실행·테스트 | 0 | JVM Run Last의 같은 테스트 필터와 다른 언어의 기존 어댑터 확인. 명시적 정지·실패·재시도 검증 | 고정 Overseer 빌드 태그·복수 후보 및 취소, Gradle 다중 모듈과 Neotest dispatch, 두 root의 정지·watch·동시 포트/늦은 attach, 로컬 HTTP |
| 6. M5 패키지·컴파일 타깃 | 5 | Go 패키지 breakpoint·race·benchmark, Rust Macro/HIR/MIR, C/C++ 정확한 컴파일 플래그 확인 | 다중 파일 Go fixture, Rust 작은 crate, CMake build dir와 두 compilation database |
| 7. M6 프로젝트 격리 | 각 기능과 병행 | 같은 세션에서 두 root가 서로의 요청·toolchain·진단을 소비하지 않음. 선택 기능은 사용 시나리오별로 검증 | A/B buffer 전환, 같은 프로젝트 이름, 경로에 공백, stale 응답, non-Nix PATH, 종료 후 상태 정리 |

A는 `just check`의 headless spec과 로컬 합성 fixture다. 외부 바이너리가 필요한 시나리오는
고정 도구를 설치한 검증 환경에서 실행해 결과를 별도로 기록한다. Linux와 macOS에서
Neovim 0.11.6을 한 번씩 확인하고, CI에서 기존 `tests/run.lua` 실행이 필요할 때 현재
`nvim-test.yml`에 같은 headless 명령을 연결한다. 실제 프로젝트, DB 또는 외부 서비스를
사용하는 B 검증은 해당 대상에서 필요한 단계에 한정한다.

Coverage·SQL UI, Spring 기본 활성화, Rust Assembly·C Sanitizer/Memory Layout, Structural
Replace·Postfix, Java command형 diff preview는 위 단계에서 검증된 사용 시나리오에 따라
독립 변경으로 결정한다. 각 변경은 해당 키맵·템플릿·언어 spec 단위로 되돌릴 수 있게 둔다.
새 저장 훅, 공통 API, 설정 변경은 rollback 검증에서 이전 진입점의 동작을 재실행한다.

## Implementation Status

2026-12-08, macOS arm64, Neovim 0.11.6 기준이다. A 는 `just check`(headless spec 22개)이고
E2E 는 전체 설정을 headless 로 띄워 실제 키맵과 실제 도구로 확인한 것이다.

| 단계 | 상태 | 확인한 것 | 남은 것 |
|---|---|---|---|
| 0 | 완료 | MyBatis 처리기 계약 spec, `just check` exit 0. 전체 통과 시 `qa` 가 수정 버퍼 때문에 멈추던 잠복 문제를 `qa!` 로 정리 | — |
| 1 M1 | 완료 | A: kind 필터, UTF-16, Visual 문자/줄/블록, 다중 client, 취소, 미지원. E2E: gopls Extract variable·Incoming Calls 이동, jdtls Extract variable/constant/method·Inline·Getter/Setter·Supertypes | Refactor diff preview(M6) |
| 2 M2a | 완료 | A: chart·중첩 chart·`Chart.yml`·Helmfile·Compose·GitLab 매트릭스. E2E: `helm_ls`/`yamlls`/`gopls`/`jsonls` attach, JSON·JSONC 스키마 진단과 completion | — |
| 3 M2b | 일부 | A: 실행 파일 없는 호스트에서 미등록, 저장 시 import 요청 0회, 명시적 정리 1회. E2E: jdtls `<leader>co` 1회, 두 번째 저장 diff 없음 | Marksman·LemMinX 실동작과 Spring Boot LS 는 **NOT_RUN**(이 호스트에 없음) |
| 4 M3 | 일부 | A: Helm·Kustomize·Kubeconform·Actionlint·Compose·Terraform Validate/Test 템플릿의 argv/cwd. E2E: 실제 설정에서 Helm chart 템플릿 버퍼에 `Helm: Template` 후보가 나오고 작업이 SUCCESS | 템플릿 방식의 Kustomize·Kubeconform·Actionlint·Terraform 실동작과 Compose(docker 없음)는 **NOT_RUN**. Nix flake output 옵션은 미구현 |
| 5 M4 | 일부 | A: 프로젝트별 Run Last·Stop·Watch, 디버그 포트 단일 점유와 늦은 준비 신호 무시, Build 가 `BUILD` 태그와 `first = false` 를 넘김, 죽은 Overseer 바인딩 제거 | 실제 Gradle 실행과 DAP attach, HTTP fixture, Coverage, SQL 은 **NOT_RUN** |
| 6 M5 | 일부 | E2E: 여러 파일 Go 패키지에서 다른 파일의 breakpoint 정지, Test/Race/Benchmark/CPU Profile 이 패키지 디렉터리에서 성공 | Rust Macro/HIR/MIR, C/C++ compilation database 는 변경 없음, **NOT_RUN** |
| 7 M6 | 일부 | A: Inspector. E2E: 같은 모듈 이름·공백 경로의 두 Go root 에서 client·진단·작업 cwd 분리 | Refactor preview, Structural Replace, Postfix 미구현 |

구현 중 스펙과 다르게 정한 것:

- Helm 템플릿의 prettier 연결을 제거했다. `name: {{ .Release.Name }}-app` 에서 구문 오류로 종료한다.
  values 는 포맷 전후 렌더 결과가 같아 유지했다.
- Neovim 0.11.6 은 Compose·GitLab CI 를 `yaml` 로만 판정해 해당 파일타입 규칙을 추가했다.
- M3a 는 처음에 전용 preview 버퍼와 `(tool, root)` 진단 연결로 구현했다가 범위 밖으로 판단해
  Overseer 템플릿으로 줄였다. 전용 키(`<leader>rp`, `<leader>rv`)는 두지 않고 `<leader>rr` 에서 고른다.
- Gradle 프로젝트 탐지와 Delve 는 Neovim 의 cwd 가 아니라 대상 root·패키지 디렉터리에서 실행한다.
  이전에는 cwd 가 다른 프로젝트일 때 실패했다.
- Outgoing Calls 는 Neovim 기본 호출 대신 대상의 `selectionRange` 로 목록을 만든다.
  기본 구현은 호출되는 파일에 호출한 쪽의 줄을 붙인다.

A/B 성능(HEAD 대 작업 트리, 새 프로세스 교대 실행, 앞 2회 제외 n=30, ms):

| 시나리오 | A p50 / p95 | B p50 / p95 | 판정 |
|---|---:|---:|---|
| startup | 124.7 / 194.0 | 125.1 / 143.4 | A/A p95 변동폭 53.5 이내 |
| 첫 Go 파일 LspAttach | 70.7 / 92.5 | 70.5 / 79.5 | 변화 없음 |
| Helm 템플릿 LspAttach | 34.0 / 43.2 | 33.1 / 52.4 | p50 변화 없음, p95 는 표본 잡음 범위 |
| 무관한 텍스트 버퍼 | 18.1 / 22.5 | 17.8 / 22.2 | 변화 없음, client 0개 |
| JSON 첫 진단, 카탈로그에 없는 파일 | 73.1 / 81.1 | 111.6 / 120.7 | **+38.5, 기준 초과** |
| JSON 첫 진단, `package.json` | 71.4 / 82.4 | 1159.5 / 1327.1 | 동등 결과 아님(B 만 스키마 진단) |

JSON 은 카탈로그 1,501개를 서버가 처리하는 비용과 스키마 원격 조회가 첫 진단을 늦춘다.
카탈로그를 고른 항목으로 줄일지는 **UNRESOLVED** 다. `<leader>cr` 키 입력에서 목록까지는
gopls 에서 p50 0.3 ms 였다.
