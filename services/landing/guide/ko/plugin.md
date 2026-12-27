# 사이드바에 카운터 추가하기

`Counter` 폴더를 만들고 그 안에 파일 두 개를 저장하세요. 사이드바의 Counter를 누를 때마다 Arch가 명령을 실행해 저장된 횟수에 1을 더하고 배지에 표시합니다.

## 명령 선언하기

아래 내용을 폴더 맨 위에 `plugin.json`으로 저장하세요. 명령 ID `increment`는 사이드바 항목과 백그라운드 스크립트의 리스너를 연결합니다. 배지를 표시할 때는 항목 ID `counter`를 씁니다.

```json
{
  "id": "org.example.counter",
  "apiVersion": 1,
  "name": "Counter",
  "version": "1.0.0",
  "summary": "Count clicks on a sidebar item.",
  "background": "background.js",
  "contributes": {
    "commands": [
      { "id": "increment", "title": "Add one" }
    ],
    "sidebarItems": [
      {
        "id": "counter",
        "title": "Counter",
        "symbol": "plus.circle",
        "command": "increment"
      }
    ]
  }
}
```

## 클릭 처리하기

매니페스트 옆에 아래 내용을 `background.js`로 저장하세요. Arch가 이 파일을 일반 JavaScript 스크립트로 불러올 때 리스너를 등록합니다. 백그라운드 프로세스가 다시 시작될 수 있으니 횟수는 플러그인 저장소에 보관하세요.

```js
arch.commands.onRun("increment", async () => {
  const count = (await arch.storage.get("count") ?? 0) + 1;
  await arch.storage.set("count", count);
  await arch.ui.setBadge("counter", String(count));
});
```

`arch.storage.get(key)`는 저장한 JSON 값을 돌려주는 프로미스를 반환합니다. 키가 없으면 결과는 `undefined`입니다. 값을 생략하고 `arch.storage.set(key)`를 호출하면 키가 삭제됩니다. `null`을 넘기면 JSON의 null 값이 저장됩니다. 배지를 지우려면 두 번째 인수를 생략하고 `arch.ui.setBadge("counter")`를 호출하세요.

## Arch에서 실행하기

1. 설정 ▸ 확장 프로그램 ▸ 확장 프로그램 추가 ▸ 파일에서 설치…를 열고 Counter 폴더를 선택하세요.
2. 이름과 요청한 권한을 확인한 뒤 설치를 누르세요. 이 예제는 권한을 요청하지 않습니다.
3. 해당 Persona의 창에서 Counter를 한 번 누르세요. 처음 설치했다면 배지에 1이 표시됩니다. 한 번 더 누르면 2가 됩니다.
4. 코드를 수정했다면 파일을 저장하고 폴더를 다시 선택하세요. 변경 내용을 확인한 뒤 업데이트를 누르세요. Arch는 설치할 때 복사한 파일을 실행합니다.

## 패키지 규격

| 필드 | Arch가 읽는 값 |
|---|---|
| `id` | 최대 128자의 역순 도메인 형식 문자열입니다. 영문자, 숫자, 하이픈으로 만든 이름 두 개 이상을 점으로 연결하세요. Arch는 ID를 소문자로 바꿉니다. 같은 Persona에서 같은 ID를 사용하면 설치된 플러그인을 업데이트합니다. |
| `apiVersion` | 현재 스크립트 API의 버전은 정수 `1`입니다. |
| `name`, `version`, `summary` | 모두 필수 문자열입니다. 플러그인의 이름, 버전, 간단한 설명을 적으세요. |
| `background` | 패키지 안의 파일 경로입니다. 명령이나 이벤트를 사용하면 꼭 필요합니다. |
| `settingsPage` | 설정 화면을 따로 만들었다면 패키지 안의 HTML 파일 경로를 적으세요. |
| `source` | 동기화를 통해 다른 Mac에도 설치하려면 패키지의 HTTPS 주소를 적을 수 있습니다. 사용자 이름, 암호, 쿼리, 프래그먼트는 제외하세요. |
| `contributes.commands` | 명령마다 고유한 `id`와 `title`을 지정하세요. 같은 ID로 `arch.commands.onRun`에 리스너를 등록하세요. |
| `contributes.sidebarItems` | 항목마다 고유한 `id`와 `title`을 지정하고 `symbol`에 SF Symbols 이름을 적으세요. `command`에 명령 ID를 쓰거나 `panel`에 패키지 안의 HTML 파일 경로를 쓰세요. |

모든 파일을 패키지 안에 두세요. 심볼릭 링크가 있거나 매니페스트에 지원하지 않는 키가 있거나 선언하지 않은 명령을 참조하면 Arch가 설치를 거부합니다. 설치가 실패하면 오류에 표시된 필드와 `plugin.json`을 기준으로 적은 파일 경로를 확인하세요.

## 명령을 다른 곳에서 실행하기

`contributes` 아래에 다음 `menus` 배열을 추가하면 플러그인 메뉴에서도 같은 카운터를 올릴 수 있습니다. 기존 `increment` 명령을 가리키므로 리스너를 또 등록할 필요가 없습니다.

```json
{
  "menus": [{ "location": "pluginsMenu", "command": "increment" }]
}
```

`arch.commands.onRun(id, listener)`의 리스너는 명령을 실행한 위치를 `invocation.source`로 받습니다. 값은 `palette`, `menu`, `contextMenu`, `shortcut`, `sidebar` 중 하나입니다. 명령에 `"takesArgument": true`를 지정하면 명령 팔레트에서 입력한 텍스트를 `invocation.argument`로 받을 수 있습니다. 명령을 감추려면 `arch.ui.setEnabled(id, false)`를 호출하고 다시 표시하려면 `true`를 전달하세요.

## 매니페스트와 JavaScript API

[패키지와 매니페스트 규격](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#package-and-manifest)에서 전체 필드와 파일 경로 규칙을 확인하세요. [JavaScript API](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#javascript-api-for-script-plugins)에는 호출 인자, 반환값, 오류가 나와 있습니다. Arch에 작업을 요청할 때는 `await`를 쓰고 권한이 없으면 발생할 수 있는 `permissionDenied` 오류를 처리하세요.

| 기능 | 선언과 호출 |
|---|---|
| 패널 | 사이드바 항목에 `command` 대신 `panel`로 HTML 파일을 지정하세요. `presentation`은 `popover` 또는 `sidebar`입니다. 명령 실행 중에 `invocation.showPanel(itemId)`로 열 수 있습니다. |
| 설정 | `contributes.settings`에 `key`, `title`, `type`을 선언하세요. `toggle`, `text`, `number`, `choice` 값은 `arch.settings.get(key)`로 읽습니다. `secret`은 `arch.secrets.get(key)`로 키체인에서 읽습니다. |
| 이벤트 | 최상위 `events`에 `pageLoaded` 같은 이벤트 이름을 넣고 `arch.events.on(kind, listener)`를 등록하세요. 플러그인이 일으킨 이벤트로 같은 동작을 반복하지 않도록 주의하세요. 설정을 선언했다면 `settingChanged` 이벤트의 `key`로 새 값을 읽을 수 있습니다. |
| 페이지 스크립트 | `contributes.pageScripts`에 `matches`와 `js` 또는 `css` 파일 목록을 적으세요. [페이지 스크립트](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#page-scripts)에서 `arch.send(message)`로 보낸 메시지는 백그라운드의 `arch.pages.onMessage(listener)`로 받습니다. 반대 방향은 `arch.pages.post(tabId, message)`와 `arch.onMessage(listener)`를 씁니다. |

## 필요한 권한만 요청하기

플러그인에 필요한 항목만 `plugin.json`의 최상위에 추가하세요. 사용자는 설치할 때 권한을 검토하고 설정 ▸ 확장 프로그램에서 변경할 수 있습니다.

| 목적 | 매니페스트 항목 | API |
|---|---|---|
| 탭 제목과 주소 읽기 | `"permissions": ["tabs"]` | `arch.tabs.list()` |
| 탭 열기와 관리 | `"permissions": ["tabs.manage"]` | `arch.tabs.open(url)` |
| 외부 서비스에 요청 보내기 | `"permissions": [{"network": ["api.example.org"]}]` | `arch.net.fetch(url)` |
| 탭 이름 제안 | `"permissions": ["tabs.rename"]` | `arch.tabs.rename(id, name)` |
| 방문 기록 검색 | `"permissions": ["history"]` | `arch.history.search(text, limit)` |
| 다운로드 목록 읽기 | `"permissions": ["downloads"]` | `arch.downloads.list()` |
| 완료한 다운로드 이름 변경 | `"permissions": ["downloads.rename"]` | `arch.downloads.rename(id, name)` |
| 텍스트 복사 | `"permissions": ["clipboard"]` | `arch.ui.copy(text)` |
| 알림 보내기 | `"permissions": ["notifications"]` | `arch.ui.notify(title, body)` |
| AI에 텍스트 보내기 | `"permissions": ["ai"]` | `arch.ai.reply(request)` |
| 플러그인에 허용된 범위에서 브라우저 도구 호출하기 | `"permissions": ["agent.browse"]` | `arch.agent.call(name, arguments)` |

[권한 규격](https://github.com/taeyoon0137/arch-browser/blob/main/docs/plugins.md#permissions)을 확인한 뒤 요청할 권한을 하나의 `permissions` 배열에 넣으세요. 최상위에 `network` 필드를 만들면 설치할 수 없습니다. `permissions` 안의 `network` 항목에 경로나 포트를 빼고 호스트 이름만 적으세요. 페이지 스크립트에는 `["https://example.org/*"]`와 같은 `sites` 목록이 따로 필요합니다. `"siteAccess": "whenInvoked"`로 설정하면 목록에 해당하는 탭에서 사용자가 플러그인 명령을 실행할 때 접근 권한이 생기고, 그 호스트를 벗어나면 권한이 사라집니다.

에이전트가 API 문서만 참고하면 될 때는 [오프라인 가이드](agents.md)를 사용하세요. Arch를 조작할 권한은 필요 없습니다.
