---
bump: minor
---

## en

### Protected Input for Agents

Arch now lets a separate program supply text or a password without putting the value in the agent conversation. The agent uses a one-use reference to fill a matching field on the specified HTTPS site. Arch leaves submission to a separate step.

The site receives the value. Existing page permissions still determine what the agent can read afterward.

> Pipe the value to arch-cli provide-input with the field type and HTTPS origin.
> Give the agent only the returned reference and identify the field. Enter the value yourself on a secure keypad.

## ko

### 에이전트의 비공개 입력

이제 별도 프로그램에서 텍스트나 비밀번호를 에이전트와의 대화에 남기지 않고 Arch에 전달할 수 있습니다. 에이전트는 일회용 참조를 사용해 지정한 HTTPS 사이트에서 유형이 맞는 입력란을 채웁니다. 양식 제출은 별도 단계로 진행합니다.

사이트는 입력값을 받습니다. 이후 에이전트가 읽을 수 있는 정보는 기존 페이지 접근 권한에 따라 달라집니다.

> arch-cli provide-input에 입력란 유형과 HTTPS 출처를 지정하고 표준 입력으로 값을 전달합니다.
> 에이전트에게 반환된 참조만 전달하고 입력란을 지정합니다. 보안 키패드에서는 직접 입력합니다.
