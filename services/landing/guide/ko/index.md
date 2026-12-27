# 플러그인

파일 두 개로 사이드바에 카운터를 추가해 보세요. `plugin.json`에 명령과 항목을 선언하고 `background.js`에서 Arch의 `arch` API로 클릭을 처리합니다. MCP는 필요 없습니다.

## 플러그인 만들기

- [사이드바에 카운터 추가하기](plugin.md)에서 명령을 만들고 배지에 횟수를 표시해 보세요. 웹사이트나 네트워크에 접근할 권한은 필요 없습니다.
- [에이전트에서 가이드 읽기](agents.md)에서 문서를 오프라인으로 읽거나 필요할 때만 MCP로 검색하는 방법을 알아보세요.

## 패키지 선택하기

| 추가할 기능 | 패키지 폴더의 매니페스트 | 참고 문서 |
|---|---|---|
| Arch 명령, 사이드바 패널, 페이지 스크립트 | `plugin.json` | [Arch 스크립트 API](plugin.md) |
| 웹 확장 프로그램 | `manifest_version`이 `3`인 `manifest.json` | [Chromium 매니페스트 규격](https://developer.chrome.com/docs/extensions/reference/manifest) |

패키지마다 매니페스트를 하나만 두세요. Arch는 `plugin.json`부터 찾습니다. 웹 확장 프로그램의 공통 인터페이스는 [Chromium API 문서](https://developer.chrome.com/docs/extensions/reference/api)를 참고하세요. Chromium과 WebKit에서 쓸 수 있는 API가 다를 수 있으니 엔진별로 확인하세요.

## Persona에 설치하기

설정 ▸ 확장 프로그램에서 플러그인을 쓸 Persona를 선택하세요. 확장 프로그램 추가 ▸ 파일에서 설치…를 누르고 폴더나 ZIP 파일을 선택하세요. 설치하기 전에 요청한 권한을 확인하세요. Persona마다 설치한 플러그인과 허용한 권한이 따로 관리됩니다.
