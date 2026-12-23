---
bump: patch
---

## en

An automation’s agent runs now need page access for the tools that save or print a page, or use an open page’s site storage or network log. Page commands, which can also print, and clearing a site’s data work as before. If a run is refused after this update, turn on Let Agent Runs Read Pages for a shell script, or open and save an automation that a program added. Agent runs that arch-cli or a plugin starts need page access for the same tools. An automation written in JavaScript is now listed as failed with the reason when its agent run is refused, while a shell script is still listed by its exit status.

## ko

자동화의 에이전트 실행이 페이지를 저장하거나 프린트하는 도구, 열린 페이지의 사이트 저장 공간이나 네트워크 기록을 다루는 도구를 쓰려면 이제 페이지 접근 권한이 필요합니다. 프린트도 할 수 있는 페이지 명령과 사이트 데이터 지우기는 전과 같습니다. 업데이트한 뒤 거절되면 셸 스크립트에서는 ‘에이전트 실행이 페이지를 읽도록 허용’을 켜고, 프로그램이 추가한 자동화는 열어서 다시 저장하면 됩니다. arch-cli나 플러그인이 시작한 에이전트 실행도 같은 도구에 페이지 접근 권한이 필요합니다. JavaScript로 작성된 자동화는 에이전트 실행이 거절되면 이제 이유와 함께 실패로 표시되며, 셸 스크립트는 지금처럼 종료 상태에 따라 표시됩니다.
