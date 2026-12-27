# 에이전트에서 가이드 읽기

[플러그인](index.md) 가이드는 필요할 때 읽기 전용 MCP 서버로 연결할 수 있습니다. 표준 입출력으로 로컬 문서를 검색합니다. 플러그인은 MCP 없이도 실행됩니다.

## 읽는 방법 선택하기

터미널에서는 서버를 등록하지 않고 아래 명령으로 바로 읽을 수 있습니다. 에이전트가 API 문서를 참고하게 하려면 `arch-plugins`를 등록하세요. 이 도구는 압축 파일 안의 문서만 읽습니다. 탭을 보거나 플러그인을 설치할 수 없습니다. 브라우저 조작에는 허가받은 클라이언트가 쓰는 `arch-mcp` 서버가 따로 있습니다. 가이드를 읽을 때는 필요 없습니다.

## 다운로드한 파일 확인하기

[arch-plugins.pyz](https://arch.taeyoon.xyz/plugins/arch-plugins.pyz)를 계속 사용할 폴더에 저장하세요. 실행 가능한 Python 코드가 들어 있으므로 신뢰할 수 있는 사본과 Python 3.9 이상을 쓰세요. 그 폴더에서 아래 명령을 실행한 뒤 목차에 나온 판본 ID와 다운로드 페이지의 판본 ID를 대조하세요.

```sh
python3 -I arch-plugins.pyz list
python3 -I arch-plugins.pyz search "sidebarItems setBadge"
python3 -I arch-plugins.pyz read ko/plugin
```

## 에이전트에 연결하기

같은 폴더에서 사용할 에이전트에 맞는 명령 하나를 실행하세요. 클라이언트 설정에 절대 경로가 저장됩니다. Claude Code 명령은 사용자 범위에 등록합니다.

```sh
codex mcp add arch-plugins -- python3 -I "$PWD/arch-plugins.pyz" mcp
```

```sh
claude mcp add --scope user --transport stdio arch-plugins -- python3 -I "$PWD/arch-plugins.pyz" mcp
```

## API에 관해 질문하기

에이전트에게 사이드바에 배지를 추가하는 방법을 물어보세요. 에이전트는 다음 세 가지 도구를 쓸 수 있습니다.

| 도구 | 인수 | 결과 |
|---|---|---|
| `list` | `{}` | 판본 ID와 두 언어의 문서 ID 목록 |
| `search` | `{"query":"sidebarItems setBadge"}` | 대소문자를 구별하지 않고 모든 검색어를 포함한 문서 목록 |
| `read` | `{"query":"ko/plugin"}` | 문서 한 편의 Markdown 원문 |

특정 판본을 지정하려면 도구 인수에 `revision`을 넣거나 터미널 명령에 `--revision`과 판본 ID를 추가하세요. 판본이 다르면 조회를 중단합니다. 새 판본을 쓰려면 압축 파일을 교체하고 클라이언트를 다시 연결하세요. 판본 ID는 브라우저 버전과 별개로 가이드와 읽기 도구의 버전을 나타냅니다.
