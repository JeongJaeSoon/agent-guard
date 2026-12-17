## v3.22.1 - 2026-12-17

- fix(bash): `;`·`&&`·`||`로 이어진 git ls-files 뒤의 검색 패턴을 보호 경로로 읽지 않는다 (#895)

## v3.22.0 - 2026-12-17

- fix(test): policy pack 비교의 launcher 사본도 PreToolUse Bash를 core에 건넨다 (#893)
- Revert "feat(native): launcher가 기본값에서도 PreToolUse Bash를 core에 건넴 (S4) (#874)" (#891)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#890)
- ci: macOS 동시 실행 상한을 2에서 4로 올린다 (#886)
- feat(write): AGENT_GUARD_WRITE_SECRET_MODE=suggest는 비밀 값 쓰기를 막고 찾은 값만 가린 글을 보여 준다 (#887)
- fix(bash): 고정 목록 for 루프 변수·여러 줄 필터·gojq에서 jq 필드 이름을 보호 경로로 읽지 않는다 (#889)
- fix(redact): 코드가 묶는 식별자와 보간만 있는 템플릿 값을 이름만 보고 가리지 않는다 (#888)
- feat(policy-pack): mask 효과로 도구 출력의 일치한 글을 가린다 (#744) (#885)
- fix(redact): secretish_env_values awk 프로그램을 인자 대신 here-document로 넘겨 Linux 단일 인자 한도를 피한다 (#883)
- fix(bash): 파일을 열 수 없는 프로그램 글의 리터럴·perl 대체 글을 경로로 읽던 오탐 줄이기 (#881)
- feat(policy-pack): ask 효과로 Claude Code 권한 확인 창을 띄운다 (#744) (#882)
- fix(prompt): 키 파일 경로나 자리표시자 할당 줄이 이어질 때 아래 줄을 위 줄의 값으로 읽지 않는다 (#668) (#878)
- feat(native): policy pack이 있어도 core가 PreToolUse를 판정한다 (#744) (#880)
- ci: Linux 전용 gate-producer-signal을 파티션 9 별도 잡으로 분리한다 (#879)
- fix(git-gate): open 정책에서 풀지 못한 git alias 뒤에도 hook 디렉터리의 스테이징된 변경을 검사한다 (#877)
- ci(perf): nightly 이슈가 packaged-performance artifact를 이름으로 받아 판정을 읽게 한다 (#715) (#876)
- feat(native): launcher가 기본값에서도 PreToolUse Bash를 core에 건넴 (S4) (#874)
- feat(native): 증명과 캐시 확인을 통과한 Bash 호출을 core가 허용 (S3) (#873)
- feat(native): git·gh 읽기 전용 사용만 Bash 증명에 넣음 (S2) (#872)
- feat(native): Bash 글 증명과 deny 패턴 확인을 넣고 bash-proven으로 넘김 (S1) (#871)

## v3.21.3 - 2026-12-15

- feat(native): Bash 넘김 줄에 S 범위가 읽는 특징을 문자로 기록 (S0) (#870)
- fix(bash): inert 줄에서 따옴표 제거 읽기가 단어를 넘어 보호 경로로 읽던 오탐 줄이기 (#868)
- chore: 저장소 주소를 94soon/agent-guard로 옮긴다 (#869)

## v3.21.2 - 2026-12-15

- fix(native): #859·#860·v3.21.1 CLI 변경을 검토한 hook core 핀 갱신 (#866)
- chore(release): v3.21.1 (#865)
- fix(redact): 코드 스팬 뒤 따옴표 캡처가 문서 문단을 통째로 가리던 오탐 수정 (#860)
- fix(redact): 화살표 함수 매개변수 목록을 비밀 값으로 읽어 아래 식별자까지 가리던 오탐 수정 (#859)
- ci: 릴리스 검증에서만 macOS를 돌리도록 native-platforms, 헬퍼 macOS, 야간 CI를 줄인다 (#863)
- ci: 공유 러너 동시 사용에 상한을 두고 같은 검사의 중복 실행을 없앤다 (#862)
- fix(bash): curl/wget 비밀 이름 deny 규칙을 명령 단위로 읽는다 (#861)
- feat(launcher): under ab, offer PreToolUse Bash to the native core and record its reason on arm s (#858)
- feat(native): PreToolUse Bash 넘김 이유 코드를 따옴표 부분집합 Q와 bytes 종류로 세분 (#857)

## v3.21.1 - 2026-12-15

- fix(redact): 코드 스팬 뒤 따옴표 캡처가 문서 문단을 통째로 가리던 오탐 수정 (#860)
- fix(redact): 화살표 함수 매개변수 목록을 비밀 값으로 읽어 아래 식별자까지 가리던 오탐 수정 (#859)
- ci: 릴리스 검증에서만 macOS를 돌리도록 native-platforms, 헬퍼 macOS, 야간 CI를 줄인다 (#863)
- ci: 공유 러너 동시 사용에 상한을 두고 같은 검사의 중복 실행을 없앤다 (#862)
- fix(bash): curl/wget 비밀 이름 deny 규칙을 명령 단위로 읽는다 (#861)
- feat(launcher): under ab, offer PreToolUse Bash to the native core and record its reason on arm s (#858)
- feat(native): PreToolUse Bash 넘김 이유 코드를 따옴표 부분집합 Q와 bytes 종류로 세분 (#857)

## v3.21.0 - 2026-12-12

- ci: macOS partition 1 시간 초과 해소를 위해 hook-launcher 스위트를 navigation 잡으로 이동 (#855)
- feat(native): 저장소 밖에 쓴 파일을 hook 코어가 직접 스캔하고, 출력 probe를 스캔보다 먼저 돌린다 (#853)
- feat(launcher): use the native hook core by default and skip it for PreToolUse calls it never answers (#852)

## v3.20.1 - 2026-12-12

- fix: 중괄호 확장 경로, 따옴표 jq 환경 덤프, 줄 끝에서 열린 코드 스팬을 같은 판정으로 읽는다 (#850)

## v3.20.0 - 2026-12-12

- chore(native): hook 코어 검토 핀을 #844·#845·#847·#848 이후 CLI에 맞춘다 (#846)
- fix(bash): 와일드카드 없는 :(glob)·:(literal) pathspec의 면제 이름을 평문 이름처럼 판정한다 (#848)
- fix(scan): 가림 규칙을 설명하는 문서의 예시 단어를 값으로 읽지 않는다 (#847)
- fix(bash): 명령 치환·함수 본문·여러 줄 jq 필터의 env 멤버를 경로로 읽지 않는다 (#845)
- fix(bash): 검색 패턴 자리의 글자를 경로로 읽지 않고, 거절 문구가 Grep 도구 없는 세션도 안내한다 (#844)
- fix(scan): Idempotency-Key 헤더의 UUID 값을 secret으로 오탐하지 않는다 (#843)
- fix(native): Native platform artifacts 체크가 hook 코어 잡까지 기다린다 (#841)
- test(native): hook 코어 차등 비교의 unlisted helper 사례가 러너 속도에 따라 갈리지 않게 한다 (#839)
- test(helper): 메모리 상한 종료 케이스의 scan이 느린 러너에서도 helper 기한 안에 끝나게 한다 (#838)
- feat(marketplace): Claude·Codex 카탈로그가 릴리스 태그에서 plugin을 받는다 (#837)
- feat(release): 릴리스 태그를 검증된 hook 코어를 더한 main 옆 커밋에 단다 (#836)
- fix(git): merge를 마무리하는 커밋은 모든 parent에 없는 줄만 검사한다 (#826)
- feat(native): PostToolUse 출력의 bearer·JWT와 binary payload를 CLI 검사로 확인하고 판정한다 (#829)

## v3.19.2 - 2026-12-08

- fix(tests): policy-pack step matches the ab launcher line (#833)
- fix(masking): accept a tab between bearer and its token (#831)
- feat(launcher): add AGENT_GUARD_NATIVE_HOOKS=ab per-call A/B measurement (#830)
- feat(native): Bash PreToolUse를 넘길 때 이유 코드를 남긴다 (#828)
- ci(native): main SHA마다 darwin hook 코어를 빌드하고 차등 시험을 돌린다 (#827)

## v3.19.1 - 2026-12-08

- fix(bash): gh api의 {owner}/{repo} placeholder가 있어도 -q/--jq 필터를 데이터로 읽는다 (#824)
- test(native): 차등 비교가 느린 러너의 scan-timeout defer를 판정 차이로 세지 않게 한다 (#823)

## v3.19.0 - 2026-12-07

- fix(shell): rc에는 세 줄 블록만 두고, 예전 긴 블록과 gitleaks PATH 두 줄을 백업과 함께 옮긴다 (#821)

## v3.18.3 - 2026-12-07

- fix(bash): cat·tee가 쓰기만 하는 here-document 본문의 낱말을 deny 패턴에서 데이터로 읽는다 (#818)
- fix(bash): 명령을 읽지 못하면 상대경로 판단과 git gate를 엄격하게 한다 (#815)

## v3.18.2 - 2026-12-07

- test(native): 차등 비교가 시간이 모자라 넘긴 호출(defer late)을 판정 차이로 세지 않게 한다 (#816)
- fix(bash): 글자 그대로의 변수 대입 문장 뒤 검색 글을 데이터로 읽는다 (#813)
- fix(scan): untracked 파일 목록과 쓰기 대상 판정이 파일 이름을 그대로 다루게 한다 (#812)

## v3.18.1 - 2026-12-07

- test(gate): 두 낱말로 쓴 $와 { 뒤 낱말을 코드로 읽는 규칙을 다시 시험으로 잡는다 (#810)
- fix(bash): 어떤 셸도 펼치지 않는 $를 낱말 글자로 읽는다 (#808)
- feat(native): 변경 파일 backstop이 있는 도구의 깨끗한 PostToolUse를 native core가 판정한다 (#806)
- ci(test): macOS 테스트 파티션 시간을 한도 대비 여유 있게 재배치한다 (#807)
- feat(native): 쓰기 backstop이 없는 도구의 깨끗한 PostToolUse를 native core가 판정한다 (#805)
- feat(native): 깨끗한 UserPromptSubmit을 native core가 판정한다 (#804)
- feat(launcher): hook-timing 기록을 UTC 날짜별 파일로 나누고 14일·64 MiB 안에서만 남긴다 (#803)

## v3.18.0 - 2026-12-06

- feat(policy): 개인 policy pack에 Read 허용과 Edit/Write 비밀 검사 예외 규칙을 더한다 (#798)
- ci: PR mutation check를 바뀐 함수의 mutant로 좁히고 릴리스 PR의 중복 run을 없앤다 (#796)

## v3.17.8 - 2026-12-06

- test(helper): 상대 HOME 케이스가 실제 client에서는 trace로, 캐시되지 않은 명령으로 확인한다 (#800)
- fix(gate): 리디렉션 뒤의 git 단어도 셸이 넘기는 그대로 읽는다 (#795)
- feat(settings): 에이전트가 닿는 명령의 보호 설정을 개인 설정 파일에서만 읽는다 (#792)
- fix(bash): 파이프 앞 명령의 2>&1과 |&를 백그라운드 &로 읽지 않아 jq 필터를 데이터로 둔다 (#793)

## v3.17.7 - 2026-12-06

- fix(bash): 따옴표 안의 빈 메서드 호출을 보호 확장자 파일 이름으로 읽지 않는다 (#788)
- fix(gate): 따옴표 없는 git -C 값 뒤의 -n 차단에 따옴표 안내를 붙이고, 런타임 subcommand 뒤의 git -c hooks 해제를 막는다 (#791)
- fix(bash): 셸이 실행하는 텍스트를 프로그램 텍스트로 다시 읽어 deny 패턴 적용 (#790)
- fix(masking): 공백이 든 꺾쇠 값을 placeholder로 읽는다 (94S-1827) (#786)
- fix(gitleaks): 키 이름으로 끝나는 검색 패턴 뒤의 경로 피연산자를 값으로 읽지 않는다 (#787)

## v3.17.6 - 2026-12-05

- fix(scan): hook 입력 스캔은 gitleaks 인라인 허용 주석을 적용하지 않는다 (#785)
- fix(bash): rg 검색 경로 . 과 echo의 따옴표 인자를 변수 덤프 deny 패턴에서 데이터로 읽는다 (#784)
- fix(audit): 보존 정리를 배치로 지워 가득 찬 상태 디렉터리에서도 네이티브 hook core가 답하게 한다 (#783)
- feat(release): 네이티브 hook core를 담은 rc 채널을 추가하고 타이밍 기록에 도구 이름을 남긴다 (#782)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#777)

## v3.17.5 - 2026-12-04

- fix(bash): 같은 명령 안에서 닫히지 않는 이스케이프된 [를 뒤 명령의 ]와 이어 보호 경로 glob으로 읽지 않는다 (#780)

## v3.17.4 - 2026-12-03

- fix(bash): gh --jq 필터 앞 operand가 같은 줄에서 한 번 할당한 변수를 확장해도 필터를 프로그램 텍스트로 읽는다 (#778)

## v3.17.3 - 2026-12-03

- fix(bash): rg 검색 패턴 예외를 띄어 쓴 --glob 값, 작은따옴표 안 백틱, 파이프로 이어진 rg, 이름 문자로 시작하는 glob operand에서도 적용한다 (#775)
- fix(hooks): 훅 입력 object 검사 프로세스가 시그널로 죽으면 malformed input이 아니라 infra-failure 정책을 따른다 (#773)

## v3.17.2 - 2026-12-02

- fix(bash): 셸마다 다르게 읽히는 따옴표가 있으면 데이터 예외를 주지 않고 git gate를 정책에 맡긴다 (#772)
- ci(native): Native redactor contracts 잡을 세 부분으로 나눠 25분 한도에 여유를 둔다 (#771)
- refactor(cli): shell 단어 파서와 git gate를 bin/lib로 옮기고 PR B 때문에 남긴 함수 넷을 이웃 모듈로 옮긴다 (#770)

## v3.17.1 - 2026-12-02

- fix(bash): awk 정규식·jq 변수 필드·이스케이프된 gh 본문을 보호 경로 operand로 읽지 않는다 (#768)

## v3.17.0 - 2026-12-02

- fix(hooks): 훅 입력 값을 꺼내는 프로세스가 죽으면 빈 값을 검사하지 않는다 (#760)
- fix(policy): 상대 경로 HOME에서 policy pack 검사의 상위 디렉터리 탐색이 끝나지 않던 문제를 고친다 (#766)
- refactor(cli): Bash 경로 검사를 bin/lib/bash-paths.sh로 옮기고 deny-path cache 이름에 모듈을 넣는다 (#763)
- feat(native): AGENT_GUARD_NATIVE_HOOKS=on이면 깨끗한 Write/Edit도 네이티브 코어가 판정한다 (#764)
- feat(policy): 조직·개인 계층의 opt-in policy pack으로 PreToolUse를 deny/warn/audit한다 (#744 Phase 1) (#745)

## v3.16.8 - 2026-12-02

- fix(release): 네이티브 코어 감사 기록의 릴리스를 임베드한 CLI의 VERSION에서 읽고 bump 뒤 코어 테스트를 PR CI에서 돌린다 (#762)
- refactor(cli): 출력 redaction과 마스킹 함수를 bin/lib/masking.sh로 옮긴다 (#759)
- chore(native): 검토한 CLI 고정값을 #753·#755·#756 뒤로 갱신하고 aarch64 Linux의 O_NOFOLLOW 값을 고친다 (#757)
- refactor(cli): gitleaks 연동 함수를 bin/lib/gitleaks.sh로 옮긴다 (#758)
- refactor(cli): UserPromptSubmit hook을 bin/lib/prompt.sh로 옮긴다 (#756)
- refactor(cli): setup과 setup-shell 명령을 bin/lib/setup.sh로 옮긴다 (#755)
- fix(gitleaks): 보고서의 tree·digest id와 API request id UUID를 Write 내용에서 막지 않는다 (#754)
- fix(hooks): 프로세스가 signal로 죽은 결과를 "검사할 것 없음"으로 읽지 않는다 (#753)
- feat(native): AGENT_GUARD_NATIVE_HOOKS=on이면 Claude Read를 네이티브 코어가 먼저 판정한다 (#751)
- test(ci): partition 3에서 가장 느린 스위트 둘을 partition 7과 8로 옮긴다 (#752)
- fix(gate): Bash 검사 단계의 앞쪽 프로세스가 signal로 죽으면 검사를 한 번 다시 한다 (#750)
- refactor(cli): 표 6개를 bin/lib 데이터 파일로 옮기고 로더를 둔다 (#747)
- feat(launcher): AGENT_GUARD_HOOK_TIMING=on이면 hook 실행 시간을 기록한다 (#748)
- fix(scan): 스캐너 입력을 파일로 넘기고, signal로 죽은 스캔은 한 번 다시 실행한다 (#746)

## v3.16.7 - 2026-11-29

- perf(post-tool): JWT·bearer 토큰 기록을 jq 한 번으로 만든다 (#742)
- test(ci): off-state 기준 비교에서 프로그램·fork 감소는 통과시키고 나열한다 (#741)

## v3.16.6 - 2026-11-29

- fix(bash): gh cache list의 jq·템플릿 프로그램 안 필드 이름을 보호 경로로 읽지 않는다 (#739)

## v3.16.5 - 2026-11-29

- fix(redact): 이슈 id 예외를 한글 전용 규칙에서 언어와 무관한 문장 규칙으로 바꾼다 (#735)
- fix(gate): 경로로 부른 텍스트 명령과 셸이 만들어 내는 git 단어를 commit/push 판정에 넣는다 (#736)
- test(mutation): 변이 검사가 CI에서도 첫 실패 행에서 멈추게 하고, 실패 행만 잡은 것으로 센다 (#734)

## v3.16.4 - 2026-11-29

- perf(redact): key가 없는 출력 줄은 대입 패턴 검사와 두 번째 읽기를 건너뛴다 (#732)
- ci(mutation): bash 변이 샤드를 7개로 늘린다 (#731)
- fix(gate): git으로 읽히지 않던 명령 단어와 git 전역 옵션 뒤의 commit/push를 판정한다 (#730)
- fix(gate): 기본값이 절대 경로인 명령 단어로 부른 git commit/push를 git으로 판정한다 (#728)
- refactor(gate): commit/push 게이트의 Orca 전용 명령 단어 로직을 일반 규칙으로 바꾸고, gh 읽기 전용 명령은 경고하지 않는다 (#727)

## v3.16.3 - 2026-11-28

- fix(bash): 메시지 값 면제에서 Orca 행을 빼고, 실행될 수 있는 파일에 쓰는 here-document 본문은 계속 스캔한다 (#725)
- fix(gitleaks): 산문에서 커밋으로 이름 붙인 git object id와 번호 붙은 dummy 자리표시자를 Write 내용에서 막지 않는다 (#722)

## v3.16.2 - 2026-11-28

- fix(deny): eval로 DB 조회 결과를 변수에 넣는 대입은 막지 않는다 (#723)
- fix(bash): ORCA_* 환경 변수 조회를 deny 패턴 예외에서 뺀다 (#720)
- chore(scan): Orca 전용 gitleaks allowlist 두 개를 제거한다 (#721)

## v3.16.1 - 2026-11-28

- fix(git-gate): here-document를 파일에 쓰는 앞 명령이 있으면 Orca CLI 단어를 확정하지 않는다 (#718) — v3.16.4에서 일반 규칙으로 대체 (#727)
- fix(cli): Orca CLI 단어 앞의 printf와 리터럴 파일 쓰기에 git 미해결 경고를 내지 않는다 (#717) — v3.16.4에서 일반 규칙으로 대체 (#727)
- perf(cli): PostToolUse의 jq 실행과 Bash PreToolUse의 awk 실행을 줄인다 (#716)

## v3.16.0 - 2026-11-27

- perf(cli): dash가 있으면 CLI를 dash로 실행한다 (#698)

## v3.15.1 - 2026-11-27

- ci(test): deny-rule-characters를 partition 8로 옮겨 macOS partition 3이 25분 제한 안에 끝나게 한다 (#712)
- fix(policy): 경로 규칙의 와일드카드를 모든 셸과 locale에서 같은 글자 단위로 맞춘다 (#710)
- fix(bash): 보호 경로 글 매칭 차단 메시지가 단어 위치를 전체 명령 글 기준으로 센다고 밝힌다 (#709)

## v3.15.0 - 2026-11-27

- fix(helper): 여러 시스템이 함께 쓰는 private 디렉터리에 다른 플랫폼용 helper가 있으면 hook은 그것을 실행하지 않고 gitleaks를 직접 실행한다 (#707)
- feat(session-start): helper를 쓸 수 있는데 설치하지 않은 사용자에게 설치하면 hook이 빨라진다는 안내를 설치마다 한 번 보여 준다 (#704)
- test(layout): 지워진 setup-shell.md의 부재를 run.sh에서 다시 확인하지 않는다 (#695)
- fix(setup): setup과 doctor가 설치된 warm helper가 답하지 않는 이유와 할 일을 한 줄로 알리고, PATH의 공식 gitleaks에도 setup --install이 helper를 설치한다 (#703)

## v3.14.1 - 2026-11-27

- fix(scan): hook 입력 스캔에 저장소의 .gitleaksignore를 적용하지 않는다 (#705)

## v3.14.0 - 2026-11-27

- fix(cli): 시그널과 KILL로 남은 임시 작업 디렉터리를 정리하고, 기존 잔여물도 자동으로 지운다 (#689)
- feat(pii)!: AGENT_GUARD_PII_HOOK_REQUEST 환경 변수를 폐기 예정으로 두고 내부 인자로 넘긴다 (#686)
- ci: 실제 gitleaks 규칙 suite 8개를 Linux Codex navigation job의 step으로 옮긴다 (#701)
- test(force-with-lease): 프롬프트 가드 행도 Claude로만 실행한다 (#700)
- feat(doctor): doctor 설정 절과 최상위 usage 정리 (P-4, P-5) (#687)
- feat(devtools): cli-differential에 hook의 로캘을 정하는 --locale 옵션을 추가한다 (#699)
- test(hooks): 같은 이벤트를 두 host로 보내던 Bash 정책 행을 Claude로 실행한다 (#697)
- test(force-with-lease): Bash 명령 검사 행은 Claude로만 실행한다 (#696)
- test(program-segments): gh/jq 프로그램 텍스트 행은 Claude 형태로만 실행한다 (#694)
- test(path-operands): 종료 코드만 보는 행은 Claude 형태로만 실행한다 (#693)
- ci: main push는 같은 tree로 통과한 PR run을 재사용하고 macOS는 nightly로 옮긴다 (#692)
- ci(mutation): fixture만 바뀐 PR은 mutation을 건너뛰고 release verify가 release SHA에서 요구한다 (#691)
- feat(doctor)!: doctor에 준 설치 인자를 폐기 예정으로 두고 setup을 안내한다 (#685)
- feat(install)!: 체크섬 주소와 설치 저장소 재정의를 폐기 예정으로 두고 테스트 모드 뒤로 옮긴다 (#684)
- test(reference-id): clean 기대 124행을 scan-path 한 번으로 묶는다 (#690)
- feat(devtools): CLI 두 빌드를 hook 입력 말뭉치로 비교하는 cli-differential 명령을 추가한다 (#688)
- feat(setup)!: CLI가 AGENT_GUARD_BIN_DIR를 gitleaks 디렉터리로 읽는 동작을 폐기 예정으로 두고 알린다 (#683)
- fix!: 알 수 없는 AGENT_GUARD_SESSION_ROLE·require-checksum 값은 이제 실패한다 (#681)
- feat(devtools): hook 지연을 arm별로 재는 hook-latency 명령을 추가한다 (#682)
- ci: bump actions/setup-go from 7.0.0 to 7.1.0 (#674)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#673)
- fix(doctor): guard가 죽어도 Codex trust probe가 스스로 끝난다 (#679)
- docs(configuration): 설정 참조를 층으로 나누고 문서 오류를 고친다 (#680)

## v3.13.9 - 2026-11-26

- feat(bash): 리뷰 세션이 다른 세션 소유 컨테이너에 들어가지 못하게 한다 (#677)

## v3.13.8 - 2026-11-26

- fix(bash): uniq 출력 피연산자 검사 보강 (#675)
- fix(bash): 순차로 이어진 gh 조회 뒤의 sed 프로그램 글과 백슬래시가 든 큰따옴표 메시지 값을 경로로 읽지 않는다 (#502) (#671)
- fix(redact): 한 줄 JSON 문자열 값 맨 앞의 콜론 키를 대입으로 읽는다 (#657) (#672)
- fix(bash): 물결표·캐럿이 든 revision의 git diff 뒤에 오는 grep 패턴을 경로로 읽지 않는다 (#626) (#670)
- test: cli-guidance가 호출한 세션의 셸 통합 마커에 기대지 않게 한다 (#619) (#669)

## v3.13.7 - 2026-11-25

- ci(test): macOS 코어·명령 정책 샤드를 파티션 6·7로 나눠 25분 제한에 여유를 둔다 (#666)
- fix(prompt): 코드 스팬 안의 빈 할당 뒤에 비어 있다는 말만 있으면 값으로 읽지 않는다 (#655) (#664)
- ci(mutation): bash 변이 샤드를 4개로 나눠 60분 제한을 넘지 않게 한다 (#665)
- fix(bash): ripgrep 설정 파일이 없으면 env 파일처럼 보이는 rg 검색 패턴을 경로로 읽지 않는다 (#663)
- fix(bash): 앞에 다른 명령이 있거나 루프 안에 있는 gh의 --jq/--template 프로그램도 경로로 읽지 않는다 (#662)
- fix(bash): 읽기 프로그램의 파일 피연산자가 실행 시점에만 정해지면 기본 모드에서 경고하고 closed 모드에서 막는다 (#507) (#638)
- fix(bash): 앞에 다른 명령이 있거나 루프 안에 있는 jq의 프로그램 글도 경로로 읽지 않는다 (94S-2135) (#661)

## v3.13.6 - 2026-11-24

- fix(redact): 위치 표시 뒤 키, 닫는 따옴표 뒤 값, escape된 JSON 안의 키를 읽는다 (#580, #555, #628) (#659)
- fix(bash): Orca CLI 단어를 쓰는 for 루프를 commit/push 게이트가 실행 시점 명령 이름으로 읽지 않는다 (#658) — v3.16.4에서 일반 규칙으로 대체 (#727)
- fix(prompt): 키 파일 경로와 채워 넣을 자리표시자를 비밀값으로 읽지 않는다 (#654) (#656)
- fix(bash): 비밀 이름 환경 변수 값을 리다이렉트·heredoc으로 파일에 쓰는 명령을 막는다 (#497) (#640)
- fix(bash): s 문장만으로 된 perl -pe/-ne 프로그램의 정규식을 보호 경로로 읽지 않는다 (#650) (#653)
- feat(hooks)!: 비밀 스캔을 실행하지 못하면 기본으로 차단하고 검사 못 한 출력을 내보내지 않는다 (#617) (#645)
- fix(bash): gh 의 -q·--jq= 값도 --jq 처럼 jq 프로그램 글로 읽는다 (#647) (#651)
- fix(release): 긴 러너 대기열에서도 릴리스 verify가 통과하도록 한다 (#648)
- fix(bash): 홈 경로 cd·경로 변수 뒤의 sed·jq 프로그램 글을 경로로 읽지 않는다 (#636) (#646)
- feat(setup): setup --install이 warm gitleaks helper도 함께 설치한다 (#569) (#642)
- fix(hooks): 버전 확인이 시간 초과해도 직전 판정으로 스캔하고, 프롬프트 대입 검사는 실패하면 한 번 다시 시도한다 (#617) (#643)
- ci: main push 실행은 더 새로운 main push가 오면 스스로 취소한다 (#652)

## v3.13.5 - 2026-11-23

- ci: macOS 코어 파티션 1이 timeout에 걸리지 않도록 파티션을 재배분한다 (#637)
- feat(helper): warm gitleaks helper를 릴리스 asset으로 싣고 설치되면 기본으로 쓴다 (#569) (#634)
- fix(hooks): Code Mode·git enum 필드를 schema 경로에서만 지키고 고정 치환 shape를 검사한다 (#599) (#635)
- fix(prompt): 스캐너가 뜨지 못해도 프롬프트의 대입 검사를 돌리고, 시간 초과한 버전 확인을 한 번 다시 시도한다 (#617) (#631)
- fix(bash): git -C/-c commit -m 메시지를 데이터로 읽고 lease 뒤 HEAD:<ref> refspec을 비밀값으로 보지 않는다 (#500, #503) (#632)
- ci: 핵심 탐지 규칙을 느슨하게 만든 변형이 테스트에 걸리는지 검사한다 (#590) (#629)
- test(redact): 같은 줄을 도구별 출력 모양으로 돌려 가리기 판정을 표로 고정하고 diff 추가 줄의 키를 읽는다 (#627)

## v3.13.4 - 2026-11-23

- fix(bash): Orca 봇의 메시지 글·문서 파일·awk 줄 필터를 보호 경로 operand로 읽지 않는다 (#624) — Orca 메시지 글 부분은 v3.16.3에서 제거 (#725)

## v3.13.3 - 2026-11-23

- fix(prompt): hand-back 보고의 빈 값·메모·문장·공백 자리표시를 값으로 읽지 않는다 (#587) (#607)

## v3.13.2 - 2026-11-22

- fix(bash): orca bot item set 의 글 옵션을 메시지 값으로 읽고 env 예시 파일 동작을 테스트로 고정한다 (#620) — Orca 글 옵션 부분은 v3.16.3에서 제거 (#725)
- fix(hooks): 가린 출력에서 host가 검사하는 필드를 지켜 Read 치환이 버려지지 않게 한다 (#618)
- fix(bash): deny 패턴과 보호 경로 검사가 따옴표 안 데이터·검색 인자·exclude pathspec을 operand로 읽지 않는다 (#616)
- chore: 호출처 없는 bench 스크립트와 make 타깃을 지운다 (#615)
- ci: 셸 instruction 수 검사를 모든 PR에 만들고 측정 경로에 닿을 때만 잰다 (#611)
- docs: 개발용 문서를 저장소에서 지우고 사용자에게 필요한 부분만 설치 안내로 합친다 (#614)
- docs: 사용자 문서에서 버전 이력 문장을 빼고 현재 동작만 남긴다 (#613)
- ci: PR에서 긴 hook 입력을 awk별 상대 시간으로 검사한다 (#594)

## v3.13.1 - 2026-11-22

- ci: 릴리스를 한 번의 실행과 PR 병합 승인으로 연결한다 (#597)
- docs: 과거 측정·개발 경위 문서를 지우고 현재 기여 안내를 CONTRIBUTING.md로 모은다 (#603)
- fix(hooks): Code Mode의 REPL·Poll 결과를 가리고 closed 모드에서 검사 못 한 출력을 보류한다 (#606)
- perf(bash): 단어마다 도는 결합에서 test 내장 명령을 없애 Bash pre-tool 비용을 되돌린다 (#605)
- fix(ci): helper off 동작을 같은 트리에서 비교한다 (#593)
- feat(plugin): plugin status --check로 버전 drift를 종료 코드로 알린다 (#604)
- ci: 스위트 실행 시간 기록과 선택 함수 해시 갱신 도구 추가 (#592)
- fix(bash): 템플릿·rg 제외 예외가 셸과 같은 단어 경계를 쓰게 한다 (#589)

## v3.13.0 - 2026-11-22

- fix(redact): 긴 줄에서 출력 가리기와 프롬프트 가드가 끝나지 않던 문제를 고친다 (#584)
- fix(redact): 줄 번호 접두가 붙은 출력에서도 필드 이름 줄을 가리지 않는다 (#578)
- fix(bash): 보호 경로 이름 패턴을 프로그램 글이 아닌 경로 피연산자에 맞춘다 (#566)
- ci(test): 제한 시간에 걸리던 CI job 두 개를 runner별로 나눈다 (#579)
- fix(redact): 자격 증명 키 이름만으로는 값을 가리지 않는다 (#561)
- refactor(cache): name the state-cache precondition both gitleaks caches share (#577)
- fix(cli): smoke-test와 setup --install이 프로세스 EXIT trap을 바꿔 끼우지 않는다 (#576)
- refactor(hook): infra 실패 도우미가 접두어 없는 전역 input·detail·mode·event를 쓰지 않는다 (#575)
- fix(scan): gitleaks가 다시 만드는 보고서 파일을 소유자만 읽을 수 있게 한다 (#574)
- refactor(bash): inert 명령 이름 규칙을 inert_command 함수 하나로 모은다 (#573)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#525)
- fix(helper): 이미 가득 찬 파이프는 읽기 전에 실제 gitleaks로 넘긴다 (#568)
- feat(deny-read): 현재 저장소에 커밋된 파일은 이름 패턴만으로 막지 않는다 (#562)
- fix(redact): mawk에서 한 줄에 키가 둘이면 앞의 할당 값을 놓치던 출력 토크나이저를 고친다 (#551)
- refactor(bash): 2>&1의 & 판정을 fd_dup_amp 하나로 모으고, <& 뒤 대입을 백그라운드로 읽지 않는다 (#572)
- chore(output): opt-in fused 출력 준비 실험을 제거한다 (#547)
- refactor(bash): 레코드 구분자 검사를 record_separator 함수 하나로 모은다 (#571)
- refactor(bash): 두 awk 프로그램이 같은 plain_word 함수를 앞에 붙여 쓴다 (#570)
- refactor(bash): git_command_records의 gate 전용 모드 이름을 tilde에서 gate로 바꾼다 (#567)
- perf(scan): gitleaks를 데워 두는 helper를 선택 기능으로 넣는다 (#548)
- docs(skill): setup-agent-guard 스킬의 한국어 4단계를 영어로 고친다 (#565)
- ci(perf): Performance evidence가 큰 출력 셸 경로 회귀를 다시 실패로 잡게 한다 (#564)
- fix(prompt): REDACTED·your-…-here 값을 자리표시자로 읽는다 (#543)
- refactor(bash): cwd를 바꾸는 명령과 옵션의 표를 분류 함수 하나로 모은다 (#563)
- fix(prompt): hand-back 보고의 따옴표 없는 $NAME 값을 변수 참조로 읽는다 (#541)
- refactor(bash): 글을 데이터로만 받는 명령 판정이 inert 명령 목록 상수를 함께 쓴다 (#558)
- perf(cache): 로그를 끈 상태에서도 AGENT_GUARD_SCAN_CACHE=on을 명시하면 캐시를 쓰고 이벤트 로그는 쓰지 않는다 (#520)
- fix(bash): gh의 --jq 옵션이 뒤따르는 jq의 필드 이름 예외를 끄지 않게 한다 (#540)
- fix(redact): 괄호로 감싼 값과 공백이 든 꺾쇠 값을 통째로 가리거나 자리표시자로 판정한다 (#514)
- ci(perf): Hook instruction count의 valgrind 패키지를 캐시하고 내려받기를 다시 시도한다 (#557)
- fix(hook): degraded 알림을 세션 중에도 10분마다 사용자에게 보이고 빠진 구성 요소를 알린다 (#516)
- perf(hook): 큰 PostToolUse 출력 마스킹에서 중복 작업 세 가지를 없앤다 (#550)
- ci(lint): ShellCheck의 dataflow 분석을 꺼서 Lint가 메모리 부족으로 죽지 않게 한다 (#556)
- chore(bench): 기록된 rust-experiment 결과 33개 파일과 report 생성기를 지운다 (#546)
- refactor(output): fused 실험 모듈에는 native 준비 단계만 남기고 탐지·묶기는 기본 함수를 쓴다 (#554)
- fix: update 뒤 wrapping opt-out 유지, 제거 뒤 git hook 안내, 플러그인 설치의 실행 가능한 CLI 안내 (#518)
- ci: hook을 바꾸는 PR에서 base와 head의 셸 명령어 수를 비교해 남긴다 (#553)
- refactor(hook): hook 입력 캐시가 키로 쓰는 jq 식을 상수로 한 번만 정의한다 (#552)
- chore: 기각된 scanner 실험, 기록성 개발 문서 3개, 2줄 래퍼를 지운다 (#545)
- fix(bash): 보호 경로 차단 메시지가 글을 바꿔 다시 시도하라고 안내하지 않고 역할별 도구를 알려 준다 (#515)
- test(hook): 배포되는 PreToolUse matcher가 넘기는 모든 도구가 검사에 닿는지 확인한다 (#544)
- fix(hook): gitleaks를 쓸 수 없어도 open 모드 PreToolUse의 보호 경로·deny 패턴 검사를 계속한다 (#519)
- refactor(hook): 파일을 쓰는 도구의 입력을 PII 게이트, 비밀 게이트, post-tool 대상 검사가 같은 함수로 읽는다 (#538)

## Unreleased

- fix(hook): gitleaks·jq·awk·setsid/perl·정책 파일이 없어 보호가 꺼진(degraded) 상태를 세션 중에도 사용자 화면에 알리고, 빠진 구성 요소의 이름을 알려 줍니다. 지금까지 사용자에게 보이는 알림은 SessionStart의 `systemMessage` 한 번뿐이었습니다. 세션 중 경고는 세션당 한 번, 모델 컨텍스트(`additionalContext`)와 exit 0의 stderr로만 나갔는데, Claude Code는 exit 0 hook의 stderr를 보여 주지 않고 `additionalContext`도 채팅에 표시하지 않습니다. 문구도 "jq, awk, git, gitleaks … 중 하나"라고만 했습니다. (#509)
  - 동작 변경: (1) open 모드(기본값)의 알림이 세션당 한 번에서 600초(10분)마다 한 번으로 바뀝니다. 표식 파일에 마지막으로 알린 시각을 적고, 로그를 켠 hook은 이미 읽어 둔 시작 시각과 비교합니다. 의존성이 모두 있는 정상 경로에는 프로세스가 하나도 늘지 않고, 알림 경로에서만 로그를 끈 hook이 `date`를, 간격이 지나 표식을 바꿀 때 `rm`을 한 번 실행합니다. 간격은 환경 변수로 바꿀 수 없고, 한 세션의 모든 infrastructure 알림이 같은 간격을 나눠 씁니다. 표식이 0으로 시작하는 시각이거나 FIFO·symlink 같은 일반 파일이 아니면 알림을 냅니다. 지금까지는 FIFO 표식이 hook을 host 시간 제한까지 멈추게 할 수 있었습니다. (2) Claude Code에서는 PreToolUse·PostToolUse·PostToolUseFailure·UserPromptSubmit·Stop의 알림(Stop에서 git이 없거나 변경 파일을 스캔하지 못한 경우 포함)이 같은 JSON 하나에 `systemMessage`로도 들어가 사용자에게 보입니다. UserPromptSubmit에서 warn 모드 메시지와 겹치면 두 문장이 한 `systemMessage`에 함께 들어갑니다. Codex는 PreToolUse 등에서 `systemMessage`를 보여 주는지 문서로 확인하지 못해 지금처럼 `additionalContext`(Stop은 stderr)만 씁니다. PostToolUse의 git backstop 실패는 출력 교체 응답과 겹칠 수 있어 지금처럼 stderr로만 냅니다. (3) 문구가 `because these are missing or unusable: gitleaks.`처럼 빠진 것(jq, awk, git, gitleaks, `setsid or perl (gitleaks process isolation)`, 정책 파일 `gitleaks.toml`·`deny-read-paths.txt`·`deny-bash-patterns.txt` 등)을 이름으로 알려 주고, 이어서 지금과 같은 설치·확인 안내 한 줄을 붙입니다. 이름으로 알린 gitleaks 누락에는 `Scanner readiness: missing.`을 덧붙이지 않습니다. 종료 코드와 판정은 바뀌지 않습니다. closed 모드는 지금처럼 호출마다 이유와 함께 막습니다. `tests/run.sh` 다섯 shard가 보낸 hook 호출 4,794개(중복을 뺀 입력 3,826개)를 Claude·Codex × 로그 켬·끔 × infra open·closed 8가지 설정과 의존성 3가지 상태(모두 있음, gitleaks 없음, jq 없음)에서 main과 비교해 종료 코드 차이 0건, stdout에 JSON 둘 이상 0건을 확인했습니다. 의존성이 모두 있으면 30,608쌍 중 30,558쌍이 바이트 단위로 같았고, 46쌍은 Claude open 모드의 infrastructure 알림(해석할 수 없는 git commit, Stop 스캔 실패)에 `systemMessage`가 더해진 것뿐이며(stderr 동일), 4쌍은 실행마다 새로 만드는 live probe `run_id`만 달랐습니다. 의존성이 없는 두 상태의 차이는 모두 알림 문구와 Claude `systemMessage`뿐이었습니다.
  - 사용자가 할 일: 없습니다. 알림이 보이면 안내대로 `/agent-guard:setup-agent-guard`(Codex는 `$setup-agent-guard`)를 실행하세요.
  - 운영자가 할 일: 없습니다. hook stdout을 직접 읽는 도구가 있다면, degraded 상태의 Claude 응답에 `systemMessage`가 더해진다는 점을 알아 두세요.
- fix(git-hooks): agent-guard를 제거한 뒤 `install.sh git-hooks`로 설치한 native git hook이 `exec: … not found`로만 실패해서, 사용자가 원인과 해결 방법을 알 수 없던 문제를 고칩니다. 문서의 제거 절차에도 git hook이 빠져 있었습니다. (#512)
  - 동작 변경: 새로 쓰는 `githooks/pre-commit`은 `exec … scan-staged` 줄 바로 앞에 `# >>> agent-guard missing-executable check >>>` 블록을 둡니다. 가리키는 실행 파일이 없거나 실행할 수 없으면, 그 경로와 함께 staged 비밀 스캔을 실행할 수 없어 커밋을 막는다는 것, 새 설치에서 `install.sh git-hooks`를 다시 실행하거나 `git config --unset core.hooksPath && rm githooks/pre-commit`으로 hook을 제거하라는 것을 출력하고 exit 1로 끝납니다. 실행 파일이 없을 때 커밋을 통과시키지 않습니다. 실행 파일이 있으면 지금처럼 `scan-staged`를 실행합니다. 이미 설치된 hook에 `install.sh git-hooks`를 다시 실행하면, 지금처럼 `exec` 줄만 고치고 나머지 줄(이전 hook 연결, 직접 고친 줄)은 그대로 두면서 이 블록을 한 번만 넣거나 새 경로로 바꿉니다. 블록 구분 줄 사이를 직접 고쳤다면 그 내용은 다시 설치할 때 새로 쓰입니다. 블록 구분 줄의 짝이 맞지 않으면 다시 쓰지 않고 거부합니다. `install.sh git-hooks --uninstall`은 넣지 않았습니다. 지금의 표시(`agent-guard … scan-staged` 줄)는 그 줄이 agent-guard 것이라는 것만 보여 주고, 같은 파일에 사용자가 더한 줄까지 지워도 되는지는 알려 주지 않기 때문입니다.
  - 문서: `docs/installation.md`의 "Removing an installation"(한국어·일본어 번역 포함)에 저장소마다 `core.hooksPath`를 해제하고 `githooks/pre-commit`을 지우는 절차, 해제하면 `.git/hooks`가 다시 실행된다는 점, `githooks/`에 다른 hook이 있으면 `pre-commit`만 지우라는 점을 더했습니다. `docs/integrations.md`의 "Native Git hook"에도 같은 내용을 적었습니다.
  - 사용자가 할 일: agent-guard를 제거하기 전에, hook을 설치한 각 저장소에서 `git config --unset core.hooksPath`와 `rm githooks/pre-commit`을 실행하세요. 이전 릴리스가 설치한 hook은 다시 설치해야 새 안내가 나옵니다. 계속 쓸 저장소에서는 이 릴리스의 `install.sh git-hooks`를 한 번 다시 실행하세요.
  - 운영자가 할 일: 없습니다.
- fix(bash): `gh api repos/o/r/contents/x.json --jq '.content' | base64 -d | jq '.entries | map(.key)'`처럼 `gh`의 `--jq` 뒤에 오는 jq 필터의 필드 이름(`.key`)이 `*.key` 파일로 읽혀 막히던 오탐을 고칩니다. 보호 경로 검사는 jq 필터의 필드 이름을 지우지만, 같은 파이프라인의 명령 자리 밖에 `jq`가 든 단어가 있으면 jq를 다시 정의할 수 있다고 보고 이 단계를 통째로 건너뛰었습니다. `gh`의 옵션 `--jq`가 이 조건에 걸렸습니다. (#502, #540)
  - 동작 변경: 첫 파이프라인에서 명령 자리에 있는 `gh`(또는 `command gh`)의 `--jq`는 jq를 다시 정의하는 단어로 보지 않습니다. 단, `--jq`가 확실히 그 옵션일 때만입니다. 하위 명령이 `--jq`를 받는 built-in(`api`, `run view|list`, `pr view|list|checks|status`, `issue view|list|status`, `release view|list`, `repo view|list`)이어야 하고, 앞에 `--`가 없어야 하며, 바로 앞 단어가 값을 받을 수 있는 옵션이 아니어야 합니다(`--paginate`·`--slurp`·`--include`·`-i`·`--silent`·`--verbose`는 허용). alias·extension은 인자를 셸로 돌릴 수 있고, `gh gist create -d --jq .env`에서는 `-d`가 `--jq`를 값으로 삼켜 `.env`가 올리는 파일이 되기 때문입니다. 그 밖의 `--jq`는 지금처럼 jq 예외를 끕니다. gh 자신의 `--jq` 필터는 바꾸지 않고 그대로 검사합니다. 그 필터를 다시 쓰면 `gh … --jq`가 든 명령마다 hook 비용이 약 12ms(+7~10%) 늘었기 때문입니다. 그래서 `gh api x --jq '.key'`처럼 gh 필터 안의 필드 이름은 지금처럼 막힙니다(남는 오탐). 계속 막히는 것: 위의 경우(`-d --jq .env`, `-- --jq .env`, `gh <alias> --jq .env`), gh의 파일 피연산자와 옵션 값(`--input secret.key`, `-F note=@secret.key`, 위치 인자), 보호 이름으로 쓰는 리다이렉션, 앞에서 정의한 alias·함수, `xargs gh`·`sudo gh`, 뒤따르는 `jq -f <보호 파일>`과 `cat id.key`.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(update): `AGENT_GUARD_COMMAND_WRAPPING=off`나 `setup-shell --no-command-wrapping`으로 명령 wrapping을 끈 사용자가 `agent-guard update`를 실행하면 wrapping이 다시 켜지던 문제를 고칩니다. update는 새 릴리스의 `bootstrap.sh`를 `AGENT_GUARD_HOME`·`AGENT_GUARD_BIN_DIR`만 넘겨 실행했고, bootstrap은 값이 없으면 on으로 보고 옵션 없는 `setup-shell`을 실행해서, rc의 관리 블록이 `shell-init-no-wrapping.sh` 대신 `shell-init.sh`를 가리키게 됐습니다. update는 exit 0이었고 알림도 없었습니다. (#511)
  - 동작 변경: `setup-shell --print-command-wrapping`을 더합니다. 옵션 없는 `setup-shell`이 다시 쓸 rc 파일(같은 셸 판별, fish는 `~/.bashrc`와 `~/.zshrc` 둘 다, `--bash`·`--zsh`·`--rc`를 주면 그 파일)의 관리 블록을 읽어 `on`/`off`를 출력하고, 아무것도 쓰지 않습니다. 찾은 블록이 모두 opt-out이면 `off`, 하나라도 wrapping을 불러오면 `on`입니다. 블록이 없으면(`--rc`로 다른 rc에 설치한 경우 등) `~/.agent-guard/shell-init.sh` 없이 `shell-init-no-wrapping.sh`만 있을 때 `off`, 그 밖에는 `on`입니다. `AGENT_GUARD_COMMAND_WRAPPING`이 비어 있으면 `agent-guard update`와 `bootstrap.sh`가 이 값을 쓰고, `off`일 때 `keeping command wrapping off, as recorded by setup-shell` 한 줄을 출력합니다. 사용자가 값을 명시하면 그 값이 우선합니다. wrapping을 켜 둔 사용자와 처음 설치하는 사용자의 동작은 바뀌지 않습니다. `--rc`로 고른 rc는 update가 알 수 없으므로, update는 지금처럼 기본 rc에도 블록을 쓰되 opt-out을 유지합니다.
  - 적용 시점: update는 내려받은 최신 릴리스의 `bootstrap.sh`를 실행하고, 그 bootstrap이 새로 설치한 CLI에 선택을 묻습니다. 그래서 이 변경이 들어간 릴리스(이하 vN)로 가는 `agent-guard update`는 이전 버전의 CLI에서 실행해도 opt-out을 유지합니다. 이전 릴리스의 `bootstrap.sh`를 직접 실행하거나, 새 `bootstrap.sh`로 `AGENT_GUARD_VERSION`을 vN보다 이전 릴리스에 고정하면 지금처럼 wrapping을 켜고 설치합니다.
  - 사용자가 할 일: 이미 update로 wrapping이 다시 켜졌다면 `agent-guard setup-shell --no-command-wrapping`을 한 번 다시 실행하세요. rc가 이미 `shell-init.sh`를 가리키므로 이 변경만으로는 되돌아가지 않습니다.
  - 운영자가 할 일: 없습니다. update나 재설치 때 wrapping을 일부러 켜려면 `AGENT_GUARD_COMMAND_WRAPPING=on`을 설정하세요.
- fix(prompt): 하위 에이전트 보고(hand-back)에 `GITHUB_TOKEN=$GITHUB_TOKEN`처럼 따옴표 없는 환경 변수 참조가 있으면, 프롬프트 가드가 보고 전체를 막고 Agent 도구 결과에서는 그 줄을 가리던 오탐을 고칩니다. 같은 참조를 큰따옴표로 감싸면(`"$GITHUB_TOKEN"`) 이미 참조로 보았지만, 따옴표가 없으면 `$`로 시작하는 낱말을 bcrypt 해시(`$2b$12$…`)처럼 값으로 보았습니다. (#541)
  - 동작 변경: 따옴표 없는 값이 `$`와 환경 변수 이름(대문자와 `_`만, 숫자 없음)뿐이면 참조로 보고 막거나 가리지 않습니다. 큰따옴표 안의 참조와 같은 모양입니다. 계속 막히는 것: 실제 값(`GITHUB_TOKEN=<값>`), 이름 뒤에 붙은 글(`$API_KEY<값>`), 소문자나 숫자가 든 `$` 낱말(`$abc…`, `$ABCD123`), bcrypt 꼴(`$2b$12$…`), 참조 줄 다음 줄의 실제 값.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(cli): 플러그인만 설치한 사용자에게 `PATH`에 없는 `agent-guard` 명령을 안내하던 문제를 고칩니다. 플러그인 설치는 `agent-guard`를 `PATH`에 넣지 않는데, 플러그인 안의 CLI가 내는 안내는 `run 'agent-guard plugin update --host claude'`처럼 짧은 이름을 썼기 때문에, 안내를 그대로 붙여 넣으면 `command not found`(exit 127)가 났습니다. (#513)
  - 동작 변경: 사용자에게 이 CLI를 실행하라고 안내하는 문구가, `PATH`의 `agent-guard`가 지금 실행 중인 설치가 아니면 실행 파일을 따옴표로 감싼 절대 경로로 적습니다(플러그인 cache의 `current` 링크가 동작하면 그 경로, 아니면 실행 중인 버전 디렉터리의 경로). 공백이 있는 경로는 큰따옴표로, `"`·`$`·백틱·백슬래시가 있는 경로는 작은따옴표로 감쌉니다. 독립·Homebrew 설치는 `PATH`에 `agent-guard`가 있으면 지금처럼 짧은 이름을 씁니다. `PATH`에 없는 상태에서 경로로 실행한 독립 CLI(저장소 checkout, `~/.local/bin`을 추가하기 전 등)도 이제 자기 경로를 적습니다. 바뀐 안내: `update`의 플러그인 거부, `plugin install`·`plugin update`의 재시도·선행 설치 안내, `check`·스캔의 `(run: … setup)`, `setup`의 gitleaks 설치·`rerun … doctor` 안내, `setup-shell`의 옵션 오류, `doctor`의 셸 연동 안내, `checksum`이 출력하는 `setup --install` 명령, SessionStart의 DEGRADED·셸 연동·버전 어긋남 알림. hook이 내는 안내(SessionStart, DEGRADED 알림의 stderr·JSON·closed 모드 거부 이유)는 어느 층에서도 바뀌지 않도록 경로를 작은따옴표로 감싸고, 경로에 `'`·`"`·백슬래시·제어 문자가 있으면 짧은 이름을 씁니다. 플러그인 경로를 적을 때는 `for a standalone install` 문구를 빼고 `(or "<경로>" setup-shell)`로 적습니다. 사용법(`Usage:`) 줄과 관리 설정 거부 문구의 명령 이름, resolver 파일의 형식 줄은 바꾸지 않습니다. 종료 코드와 동작은 바뀌지 않습니다.
  - 사용자가 할 일: 없습니다. 플러그인만 설치했다면 안내에 나온 경로를 그대로 실행하면 됩니다.
  - 운영자가 할 일: 없습니다. 안내 문구의 `agent-guard`를 문자열로 찾는 스크립트가 있다면, 플러그인 설치에서는 경로가 들어간다는 점을 알아 두세요.
- fix(redact): mawk에서 한 줄에 키가 둘 이상이면 출력 마스킹이 앞의 할당 값을 놓치던 문제를 고칩니다. 출력 값 토크나이저(`secretish_env_values`)는 할당 위치를 awk `match()`로 찾는데, Debian·Ubuntu의 기본 awk인 mawk 1.3.4의 `match()`는 가장 왼쪽 일치 대신 더 오른쪽의 더 긴 일치를 돌려줄 때가 있습니다. 그래서 `log password: <값1> [refresh_token: <값2>]` 같은 줄에서 mawk는 `<값2>`만 가렸고, gawk와 busybox awk는 둘 다 가렸습니다. 합성 입력 5,462개 중 13개에서 mawk만 값을 덜 찾았고(측정), 그 13개는 PostToolUse 출력에서도 앞의 값이 그대로 나갔습니다(측정, Claude·Codex). (#549, #551)
  - 동작 변경: 할당 탐색이 `match()`가 돌려준 일치보다 앞에서 끝나는 일치가 없을 때까지 그 앞부분을 다시 확인합니다. 무엇을 비밀 값으로 보는지는 바뀌지 않습니다. gawk와 busybox awk의 결과는 그대로이고(5,462개 입력 × 5가지 입력 방식에서 수정 전 gawk와 차이 0건, 측정), mawk는 이제 같은 결과를 냅니다. mawk를 쓰는 환경에서는 지금까지 가려지지 않던 앞의 값이 `[REDACTED]`로 바뀝니다. 지금까지 가려지던 값은 모두 계속 가려집니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(bash): 보호 경로 글 매칭(`bash_protected_path_text_match`)으로 막힌 Bash 명령의 차단 메시지가 "명령이 보호 파일을 읽지 않는다면 매칭된 글을 경로 모양이 아니게 바꿔 다시 시도하라"고 안내하던 문장을 지웁니다. 에이전트는 이 안내대로 같은 일을 다른 모양으로 다시 시도했고, 같은 기법으로 보호 파일을 실제로 읽는 명령도 통과할 수 있었습니다. "Read, Edit or Write 도구를 쓰라"는 안내도 보호 파일에는 맞지 않았습니다. Read도 같은 목록으로 막힙니다. (#507)
  - 동작 변경: 판정과 종료 코드는 바뀌지 않고 메시지만 바뀝니다. 보호 경로 차단은 역할별 도구를 host에 맞게 안내합니다. Claude에서는 일반 파일에 Read·Edit·Write, 파일 이름 찾기에 Glob, 내용 검색에 Grep(보호 경로 밖)을 쓰라고 하고, Read로도 보호 파일을 열 수 없다고 적습니다. Codex에서는 일반 파일을 `apply_patch`로 고치고 그 파일 하나만 다루는 셸 명령으로 읽으라고 하고, Codex의 검색은 셸 명령으로 하므로 이름·내용 검색은 보호 파일이 없는 경로로 한정하라고 적습니다. 두 host 모두 보호 파일의 존재 확인과 메타데이터 조회는 지원하지 않으며, 꼭 필요하면 사용자가 직접 실행하라고 하고, deny 목록을 약하게 하거나 검사를 통과하려고 명령 모양을 바꾸지 말라고 적습니다. `AGENT_GUARD_DENY_READ_MODE=mask`에서는 Read가 마스킹된 보기만 보여 준다고 적고, 마스킹된 보기 밖의 확인과 메타데이터 조회를 지원하지 않는다고 적습니다. mask 모드의 마지막 줄 안내도 Codex에서는 "read tool"을 빼고 `cat <path>`만 적습니다. deny 패턴 차단의 "do not retry it in another form"은 그대로 두고, Codex에서는 그 뒤의 "Read files with the Read tool"을 "Read an ordinary file with a shell command on that file alone"으로 바꿉니다(Codex는 파일을 셸 명령으로 읽습니다). `docs/operations.md`의 "경로 모양이 아닌 표현을 쓰라"는 안내도 같은 내용으로 고쳤습니다. 알려진 잔여: 실행 시점에만 정해지는 피연산자(`cat "$(printf …)"` 형태)로 보호 파일을 읽는 명령은 계속 통과합니다. 이 판정 변경(#507의 제안 (b))은 별도로 결정합니다.
  - 사용자가 할 일: 없습니다. 보호 경로 차단 메시지를 글자 그대로 비교하는 스크립트가 있으면 새 문구로 바꾸세요.
  - 운영자가 할 일: 없습니다.
- fix(prompt): 하위 에이전트 보고(hand-back)나 예시 설정을 옮긴 글에 `SESSION_SECRET=REDACTED`, `CLIENT_SECRET=your-client-secret-here`처럼 값 자리를 표시한 글이 있으면 프롬프트 가드가 보고 전체를 막고 Agent 도구 결과에서는 가리던 오탐을 고칩니다. 지금까지 자리표시자로 본 것은 `example_token`·`dummy_secret`·`not-a-real-key`·`<your-api-key>`·`<redacted>`·`***`뿐이었습니다. (#543)
  - 동작 변경: 값 전체가 `redacted`(대소문자 무관)이거나, `your`와 `here` 사이의 낱말이 모두 기존 자리표시자 낱말 목록(`api`·`client`·`secret`·`token`·`key` 등)에 있는 `your-…-here`·`your_…_here`이면 자리표시자로 보고 막거나 가리지 않습니다. gitleaks 설정의 자리표시자 allowlist에도 같은 두 모양을 값 전체에 고정해 넣었습니다. 지금 gitleaks 규칙도 이 값들을 잡지 않지만, 두 판정이 앞으로 어긋나지 않게 맞춘 것입니다. 계속 막히는 것: 이 낱말에 글이 붙은 값(`REDACTED<값>`, `redacted-<값>`), 틀 안의 실제 값(`your-<값>-here`), 목록에 없는 낱말(`your-prod-billing-key-here`), `here` 뒤의 글, `your`로 시작하지 않는 틀(`my-real-key-here`), 자리표시자 줄 다음 줄의 실제 값, 짧은 실제 비밀번호, 그리고 `changeme`·`change-me`·`change_me`. 이 값은 예시에도 쓰이지만 실제 기본 비밀번호와 구분할 수 없어서 계속 값으로 봅니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- perf(hook): 큰 PostToolUse 출력 마스킹에서 같은 일을 두 번 하던 곳 세 군데를 없앱니다. (1) 262,144자(256Ki자)를 넘는 hook 입력을 JSON 캐시 준비 함수에 인자로 넘겨 한 번 복사한 뒤에야 거절했습니다. (2) 출력 마스킹이 Figma 도구인지 보려고 hook이 이미 읽은 도구 이름을 다시 읽었고, 캐시가 없는 입력(262,144자를 넘는 큰 출력 등)에서는 그때마다 jq를 실행했습니다. (3) 출력 상한 검사와 큰 출력 사전 검사가 같은 출력의 바이트 수를 따로 셌습니다. `Performance evidence`의 dense-controls 시나리오(280KB 출력) hook 1회의 dash 명령어 수(callgrind, 부모와 subshell 합계)가 481.98M에서 420.87M으로(-12.7%), 다른 큰 출력 시나리오 다섯 개(39~260KB)가 7.0~7.2% 줄어듭니다. (#550)
  - 동작 변경: 판정과 출력은 바뀌지 않습니다. hook은 입력 길이(문자 수)를 먼저 재고, 262,144자를 넘으면 빈 인자를 넘겨 캐시를 전과 같은 초기 상태로 둡니다. 출력 마스킹은 hook이 같은 식(`.tool_name // .tool // .name // empty`)으로 읽은 이름을 받고, 큰 출력 사전 검사는 상한 검사가 센 바이트 수를 받습니다. 바이트 수를 셀 수 없으면 상한 검사가 참을 돌려 사전 검사까지 가지 않습니다. `Performance evidence`의 21개 케이스를 Claude·Codex × 감사 상태 off·warm·cold에서 main과 같은 입력·환경으로 돌려(호출 168회) 종료 코드·stdout·stderr 차이 0건을 확인했습니다. 바뀐 코드를 타지 않는 작은 hook 일부는 늘어난 스크립트를 읽는 비용으로 명령어 수가 0.15% 이하 늘어납니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(hook): gitleaks나 그 설정만 없을 때 `AGENT_GUARD_INFRA_FAILURE_MODE=open`(기본값)의 PreToolUse가 보호 경로 검사와 deny 패턴 검사까지 건너뛰고 모든 도구 호출을 경고만 남긴 채 통과시키던 문제를 고칩니다. hook 의존성 gate(`hook_dependencies_ready`)가 jq·awk·deny 목록과 gitleaks를 한 조건으로 묶었기 때문에, gitleaks 하나가 없으면 gitleaks가 필요 없는 검사도 돌지 않았습니다. (#506)
  - 동작 변경: open 모드에서 jq·awk·`deny-read-paths`·`deny-bash-patterns`가 모두 준비되어 있고 gitleaks(setsid·Perl 격리 도우미 포함)나 그 설정만 없으면, PreToolUse가 보호 경로 검사(Read·Grep·Glob·Bash·네트워크 입력), Bash deny 패턴과 live probe, git hook 우회 플래그 거부, 넓은 Grep 내용 검색 거부, PII 입력 gate를 그대로 돌리고 비밀 스캔만 건너뜁니다. 스캔을 건너뛴 호출은 지금처럼 세션당 한 번 경고하고 통과하며, 경고 문구는 "the secret scan did not run; protected-path and deny-pattern checks still run"으로 바뀌었습니다. closed 모드, jq·awk나 deny 목록이 없는 경우, gitleaks가 있는 경우의 판정과 출력은 바뀌지 않습니다. PostToolUse·PostToolUseFailure·UserPromptSubmit·Stop은 지금처럼 open에서 검사 없이 통과합니다. 그래서 gitleaks 없이 open으로 돌던 환경에서는 gitleaks가 있을 때 막히던 명령이 다시 막힙니다. `tests/run.sh`와 fixture의 hook 입력 4,720개를 Claude·Codex × open·closed × gitleaks 있음·없음에서 main과 비교한 결과, gitleaks가 있거나 closed인 설정은 종료 코드·stdout·stderr 차이 0건이었고, gitleaks 없는 open에서 새로 막힌 PreToolUse 1,948건(deny 목록 경로를 가리키는 Bash 1,291건, deny 패턴 401건, 보호 파일 접근 157건, git hook 우회 76건, PII 20건, 넓은 Grep 2건, live probe 1건)은 모두 gitleaks가 있는 main에서도 막히는 입력이었습니다. 새로 통과한 입력은 없습니다. gitleaks가 있는 main에서 막히던 기존 보호 경로 오탐도 이 설정에서 다시 막힙니다.
  - 사용자가 할 일: 없습니다. gitleaks 없이 쓰던 환경에서 정상 명령이 보호 경로·deny 패턴으로 막히면, gitleaks가 있는 환경과 같은 안내(Read·Edit·Write 도구 사용 등)를 따르세요.
  - 운영자가 할 일: 없습니다. 비밀 스캔까지 받으려면 지금처럼 gitleaks를 설치하세요.
- perf(cache): `AGENT_GUARD_LOG_MODE=off`에서도 `AGENT_GUARD_SCAN_CACHE=on`을 명시하면 gitleaks readiness 캐시·스캔 clean 캐시·보호 경로 정규식 캐시를 private state 디렉터리에 쓰고, 이벤트 로그는 쓰지 않습니다. 지금까지는 `audit_begin`이 로그를 끄면 바로 돌아가서 state 디렉터리와 `AG_STATE_DIR`을 준비하지 않았고, 그래서 세 캐시가 모두 꺼졌습니다. 같은 Bash 명령을 반복하는 PreToolUse가 hook마다 gitleaks를 두 번(version probe 1, 스캔 1) 더 실행했고, 이 결합은 문서에 없었습니다. (#510)
  - 동작 변경: 설정을 바꾸지 않은 사용자는 바뀌지 않습니다. `AGENT_GUARD_LOG_MODE=off`의 기본값은 지금처럼 state 디렉터리에 아무 파일도 쓰지 않고 캐시도 쓰지 않습니다. `AGENT_GUARD_LOG_MODE=off`와 `AGENT_GUARD_SCAN_CACHE=on`(정확히 `on`)을 함께 두면 state 디렉터리를 로그를 켰을 때와 같은 검사(절대 경로, 경로에 symlink 없음, 현재 사용자 소유, mode 700)로 준비하고, 검사를 통과할 때만 `gitleaks-probe`, `gitleaks-clean/`, `deny-path-regex-*`를 씁니다. 이벤트 파일(`event-*`)과 live-probe marker는 만들지 않고, 보존 정리와 로그 안내 문구도 실행하지 않습니다. 검사를 통과하지 못하면 아무것도 쓰지 않고 캐시 없이 동작합니다. 로그를 켠 상태의 `AGENT_GUARD_SCAN_CACHE=off`는 지금처럼 스캔 clean 캐시만 끕니다. 판정과 출력은 캐시와 관계없이 같습니다. 이 머신 측정(gitleaks 8.30.1, 캐시가 데워진 상태, 15회 중앙값, main `4af74cb` 기준): 로그 끔·캐시 켬의 Bash `git status` PreToolUse는 967ms → 110ms, gitleaks 실행 2번 → 0번, exec/fork 46/115 → 40/96이고, Write는 903ms → 544ms, gitleaks 2번 → 1번입니다. 설정을 바꾸지 않은 로그 켬·로그 끔은 main과 exec/fork/gitleaks 횟수가 같고 지연 차이는 측정 잡음 안입니다. `tests/run.sh` 다섯 shard가 보낸 hook 입력 4,231개(중복 제거)를 Claude·Codex × 로그 켬·끔 × infra open·closed 8가지 설정에서 main과 비교해 종료 코드·stdout·stderr 차이가 0건이었습니다.
  - 사용자가 할 일: 로그를 끈 채로 hook 지연을 줄이려면 `AGENT_GUARD_SCAN_CACHE=on`을 함께 설정하세요. 캐시 파일에 무엇이 저장되는지는 `PRIVACY.md`의 Local support log 절에 적었습니다. 이미 `AGENT_GUARD_LOG_MODE=off`와 `AGENT_GUARD_SCAN_CACHE=on`을 함께 설정해 두었다면, 이 버전부터 state 디렉터리에 캐시 파일이 생깁니다. 원하지 않으면 `AGENT_GUARD_SCAN_CACHE`를 지우세요.
  - 운영자가 할 일: 로그를 금지해 `AGENT_GUARD_LOG_MODE=off`를 배포하는 곳은, 캐시 파일(해시, gitleaks 경로·파일 identity·버전, deny 목록 정규식)이 허용되는지 확인한 뒤에만 `AGENT_GUARD_SCAN_CACHE=on`을 함께 배포하세요.
- docs(skill): `setup-agent-guard` 스킬의 4단계(`gitleaks version isolation requires setsid or perl` 대응)가 한국어로만 적혀 있던 것을 영어로 고칩니다. 스킬의 나머지 단계가 모두 영어인 것에 맞춘 것입니다. `/doctor prompt-audit`로 플러그인의 스킬 2개, Codex 스킬 2개, 명령 2개를 점검했고 다른 지적은 없었습니다. (#565)
  - 동작 변경: CLI 동작은 바뀌지 않습니다. 지침의 내용(gitleaks를 다시 설치하지 않는다, `util-linux` 또는 Perl 설치 명령을 보여 주고 승인을 받는다, `setup --install`도 이 도구를 자동으로 설치하지 않는다)은 그대로이고, 한 가지를 더했습니다. gitleaks와 이 도구가 둘 다 없으면 `setup`은 위 문구를 내지 않고 `setup --install`이 `install a gitleaks process-isolation helper:`로 멈추므로, 이 문구로 멈췄을 때도 같은 단계를 따르게 했습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(scan): 출력 가리기가 gitleaks에 넘기는 보고서 파일을 소유자만 읽을 수 있게 유지합니다. 이 보고서에는 찾은 값이 가려지지 않은 채 들어갑니다. gitleaks는 `--report-path` 파일을 지우고 다시 만들기 때문에, CLI가 0600으로 만들어 둔 권한 대신 호출한 프로세스의 umask가 적용됐습니다(umask 022에서 `-rw-r--r--`). (#559)
  - 동작 변경: 보고서를 쓰는 gitleaks 호출을 `umask 077` 아래에서 실행합니다. 판정·출력·실행 프로그램 수는 바뀌지 않습니다. 임시 파일은 보통 호출마다 만드는 run 디렉터리(0700) 안에 있어 영향이 없었고, run 디렉터리를 만들지 못해 공유 `TMPDIR`에 파일이 놓인 경우에만 다른 사용자가 읽을 수 있었습니다. warm gitleaks helper를 켠 경로는 이미 CLI가 만든 파일에 그대로 씁니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- ci(perf): hook을 바꾸는 PR에서 base와 head의 셸 명령어 수를 비교해 job summary에 표로 남기는 비차단 job(`Hook instruction count`)을 더합니다. Performance evidence는 경로 필터 때문에 hook만 바꾼 PR에서 돌지 않아, hook 비용 변화가 머지 뒤 nightly에서야 보였습니다. (#553)
  - 동작 변경: 제품 동작은 바뀌지 않습니다. `bin/agent-guard`·`config/`를 바꾸는 PR에서 PR을 merge한 결과와 그 첫 부모(base)로 합성 이벤트 6개(dense-controls, Edit PreToolUse, 제어 연산자로 이은 Bash PreToolUse, Bash PostToolUse, UserPromptSubmit, 기준용 `version`)를 callgrind로 한 번씩 실행해, dash가 실행한 명령어 수(exec한 jq·awk·git·gitleaks 제외)와 `version` 차이로 추정한 스크립트 크기 몫, 종료 코드·출력 차이를 보입니다. 늘어도 job은 실패하지 않고 warning만 남기며, 측정하지 못했을 때만 실패합니다. 같은 트리끼리도 이벤트마다 수천까지 달라지므로, `version`이 그대로(±100)이고 나머지가 1만 안이면 "변화 없음"으로 보이고, `version`이 바뀌었으면 나머지가 base의 0.05%(최소 2만) 안일 때 "스크립트 크기만"으로 보입니다. native 출력 redactor 없이 셸 경로만 재고 `bin/agent-guard`를 직접 실행하므로, Performance evidence와 `hooks/` launcher의 비용을 대신하지 않습니다. 로컬에서는 측정이 약 20초 걸렸습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다. hook을 바꾸는 PR에서는 이 job의 summary로 비용 변화를 확인할 수 있습니다. 필수 check로 둘지는 유지관리자가 정합니다.
- fix(redact): 도구 출력 가리기와 프롬프트 가드가 괄호로 감싼 값과 공백이 든 `<...>` 값을 반쯤만 다루던 문제를 고칩니다. 따옴표 없는 값 끝의 닫는 괄호를, 여는 괄호가 값 맨 앞에 있어도 벗겨서 `Token: [hidden]`이 `Token: [REDACTED]]`, `Token: (hidden)`이 `Token: [REDACTED])`가 됐습니다. 또 따옴표 없는 값을 첫 공백에서 잘라서 `API_KEY=<your key>`가 `API_KEY=[REDACTED] key>`가 됐고, `API_KEY=<hunter2 Summer>`처럼 꺾쇠 안에 든 실제 값은 둘째 단어부터 보였습니다. Codex host의 additionalContext에도 같은 글이 나왔습니다. (#508)
  - 동작 변경: (1) 값 맨 앞의 `[`·`(`·`{`와 짝이 맞는 닫는 괄호를 값과 함께 가려 `[REDACTED]` 하나만 남깁니다(`[[…]]`처럼 겹친 괄호와 `f(token=[…])` 포함). (2) 따옴표 없는 값이 `<`로 시작하고 같은 토큰 안에서 `>`로 닫히며 안에 공백이나 탭이 있으면 그 범위를 한 값으로 봅니다. 안의 모든 단어가 기존 자리표시자 단어 목록(`your`, `key`, `password` 등)에 있을 때만 자리표시자로 보고 가리지 않으며(`<your key>`, `<your password>`, `<YOUR KEY>`), 그 밖에는 범위 전체를 가립니다(`<hunter2 Summer>`, `<correct horse battery>`). 하이픈 형태(`<acme-pat>`)에 주던 "끝 단어가 placeholder 명사면 인정" 예외는 공백 형태에 주지 않으므로 `<correct horse key>`는 가립니다. 탭이 든 범위도 자리표시자로 보지 않습니다. 범위 바로 뒤에는 닫는 괄호와 따옴표만 올 수 있고(`<your key>)`), 그 뒤나 범위 뒤에 다른 글이 붙거나(`<your key>.`, `<your key>)q7x`), 닫히지 않거나, 줄이 바뀌거나, 꺾쇠가 겹치면 지금처럼 첫 단어로 판정합니다. (3) 자리표시자가 아닌 값은 지금처럼 첫 단어(괄호를 벗긴 값)로 가릴지 정하고, 기존 literal을 그대로 낸 뒤 더 넓은 범위를 표시한 기록으로 하나 더 냅니다. literal은 긴 것부터 적용되므로, 넓힌 범위가 다른 비밀(gitleaks·JWT·bearer·알려진 dotenv 값 포함)과 일부만 겹칠 수 있으면 길이와 관계없이 그 범위를 버리고 main과 똑같이 가립니다. 겹칠 가능성은 선형 시간으로 보수적으로 판정합니다. 범위를 남기는 것은 어떤 글에서도 다른 literal과 일부만 겹칠 수 없을 때뿐이라서, 적용 순서를 글자 수로 정하든(jq·Rust) 바이트 수로 정하든(`agent-guard exec`) 다른 literal이 가리는 글은 그대로입니다. 잘못된 UTF-8이 든 64 KiB 이하 출력을 다루는 `agent-guard exec` raw 경로는 bundle literal을 나중에 적용하므로 범위를 내지 않습니다. 그래서 그 경로에서는 `[hidden]`이 지금처럼 `[REDACTED]]`, `<hunter2 Summer>`가 `[REDACTED] Summer>`로 남고(main과 같음), 공백 든 자리표시자를 가리지 않는 변경만 적용됩니다. 바뀌는 것은 남던 닫는 괄호와 꺾쇠 안 뒷단어가 함께 가려지는 것, 그리고 공백 든 자리표시자를 가리지 않고 프롬프트 가드가 막지 않는 것뿐입니다. `[hidden]`·`(hidden)` 같은 상태 단어는 계속 가립니다. 재마스킹 방지(`password=[REDACTED]"}`)는 그대로이고, Rust redactor helper는 literal을 적용하기만 하므로 바뀌지 않습니다. gawk·mawk·BWK awk·busybox awk에서 결과가 같습니다.
  - 사용자가 할 일: 없습니다. 프롬프트에 문서의 자리표시자를 쓸 때 `<your api key>`처럼 자리표시자 단어로만 쓰면 막히지 않습니다.
  - 운영자가 할 일: 없습니다.
- ci(perf): Performance evidence(nightly, 릴리스 PR, 수동 실행, 측정을 바꾸는 PR)가 큰 출력 셸 경로의 회귀를 다시 실패로 잡게 합니다. `Packaged performance evidence`의 공개 v3.7.0 비교에 PostToolUse 사례 `dense-controls`(280KB급 큰 출력)와 `small-clean`(흔한 작은 출력)을 더하고, 새 job `Shell instruction count against the latest release`가 측정 커밋과 가장 최근 릴리스 태그의 셸 명령어 수를 비교합니다. 벽시계 비교는 셸 회귀를 gitleaks·jq 시간에 희석해, #505가 dense-controls의 셸 일을 21% 늘렸을 때도 packaged 비교에서는 약 +3%로만 보였습니다. (#564)
  - 동작 변경: 제품 동작은 바뀌지 않습니다. 새 job은 어떤 이벤트든 스크립트 크기 몫을 뺀 나머지가 릴리스의 +5%를 넘으면 실패하고, 릴리스 태그를 찾지 못하거나 측정하지 못해도 실패합니다(변화 없음으로 보이지 않음). 공개 v3.7.0 비교의 임계값(+5%), 쌍 수(9쌍, 확인 21쌍), 재측정 방식은 그대로이고 사례만 4개에서 6개로 늘었습니다. nightly 이슈 본문에 새 job의 표와 판정이 들어갑니다. PR의 `Hook instruction count`는 지금처럼 차단하지 않습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다. 새 job이 실패하면 표의 이벤트를 보고, 기능 추가로 일이 실제로 늘어난 것인지 회귀인지 유지관리자가 판단합니다. 이 job은 native 출력 redactor 없이 셸 경로만 재고, 릴리스 사이에 +5% 미만으로 쌓이는 증가는 잡지 못합니다.
- perf(scan): gitleaks를 데워 두는 helper를 켜야 동작하는 선택 기능으로 넣습니다. 스캔마다 새 gitleaks 프로세스가 뜨고, 한 번(약 500~570ms)의 대부분이 정규식 엔진(go-re2/wazero) 초기화와 규칙 224개 컴파일이며 2KB 스캔 자체는 1ms가 안 됩니다. helper(`agent-guard-gitleaks-helper`)는 gitleaks 8.30.1 라이브러리를 공식 릴리스와 같은 빌드 태그(`gore2regex`)와 같은 모듈 버전으로 링크해 detector를 한 번만 컴파일해 두고, CLI는 gitleaks 대신 작은 클라이언트(`agent-guard-scan`)를 실행합니다. 이 머신(4 vCPU)에서 데워진 뒤 hook 지연(중앙값)은 Bash PreToolUse 551→110ms, Edit PreToolUse 487→54ms, UserPromptSubmit 506→61ms, PostToolUse Read 572→128ms, 변경이 있는 작업 트리의 PostToolUse Bash 1,573→200ms, Edit 1,602→215ms입니다. (#537)
  - 동작 변경: 끈 상태(기본값)에서는 판정·출력·실행 프로그램 수가 바뀌지 않습니다(hook fixture 14개·`scan-staged`·`scan-path` × Claude·Codex × 로그 켬·끔 × (변수 없음·없는 클라이언트 경로)의 128회를 main과 비교해 차이 0건이었고, 실행 프로그램 수와 fork 수도 같았습니다. 이 128회는 도입 시점의 측정입니다. CI는 이제 같은 트리에서 변수 없음과 없는 클라이언트 경로의 64쌍을 비교하고, helper 호출부를 바꾸는 PR은 변수 없는 상태를 main과도 비교합니다. helper 함수를 바꾸면 종료 코드·출력·실행 프로그램 수·fork 수를, 래퍼를 부르는 함수만 바꾸면 프로그램 수와 fork 수만 봅니다). `AGENT_GUARD_GITLEAKS_HELPER`가 빌드한 클라이언트의 절대 경로이면, CLI가 쓰는 두 가지 `gitleaks stdin` 호출을 helper가 답합니다. helper는 사용자·helper 바이너리·설정 바이트마다 하나만 뜨고 여러 세션이 함께 쓰며, 600초 동안 요청이 없거나 최고 상주 메모리가 160MiB를 넘으면 답한 뒤 스스로 끝납니다. 측정한 상주 메모리는 59~65MiB(1MiB·밀집 300KB 입력 뒤 40~42MiB, 최고 77MiB, 네 세션 동시 사용 중 65MiB)이고, 지금 방식의 gitleaks 한 번은 58~77MiB를 씁니다. helper가 없거나, 응답이 없거나 잘리거나, 다른 버전·설정이거나, 다른 사용자의 소켓이면 실제 gitleaks를 실행하고, 그것도 실패하면 지금의 "실행하지 못함" 경로(`open` 경고, `closed` 차단)입니다. helper 실패가 깨끗한 스캔이 되는 경로는 없습니다. 공식 릴리스와 정규식 엔진이 다른 gitleaks(Homebrew·`go install` 빌드 등 Go `regexp` 빌드), `gitleaks dir`(`scan-path`, GitHub Action), `.gitleaksignore`가 있는 디렉터리, 한 번의 read로 다 오지 않은 파이프 입력(이미 64KiB 이상 쌓인 파이프 포함), 1MiB를 넘는 파일, 16MiB를 넘는 보고서, `[extend] path` 설정은 계속 실제 gitleaks로 스캔합니다. fixture·upstream testdata·`tests/run.sh` 스캔 입력의 공식 gitleaks 대비 차분에서 종료 코드·stdout·stderr·finding 차이는 0건입니다(finding 순서와 로그의 시각·소요 시간은 공식 gitleaks끼리도 달라 제외). 256KiB를 넘는 입력의 복사량은 `bench/gitleaks-helper/large-v370.sh`로 잰 결과(Linux, helper를 포함한 모든 프로세스의 read·write 바이트) 공개된 v3.7.0보다 많아야 0.3MiB 더 많았습니다. 이미 64KiB가 쌓인 파이프는 클라이언트가 읽기 전에 실제 gitleaks로 넘기기 때문이고, 파이프가 아직 덜 찼거나 16KiB에서 시작하는 macOS에서는 전처럼 replay할 수 있습니다(결과는 같습니다).
  - 사용자가 할 일: 없습니다. 써 보려면 소스 checkout에서 `sh scripts/build-gitleaks-helper.sh "$HOME/.agent-guard/gitleaks-helper"`로 빌드하고(Go 필요), 호스트 시작 환경에 `AGENT_GUARD_GITLEAKS_HELPER="$HOME/.agent-guard/gitleaks-helper/agent-guard-scan"`을 두고 재시작하세요. `AGENT_GUARD_GITLEAKS_BIN`을 설정했거나 `AGENT_GUARD_LOG_MODE=off`이면(`AGENT_GUARD_SCAN_CACHE=on`으로 캐시를 켰어도) 쓰지 않습니다. 켜 둔 동안 스캔한 글은 helper 메모리를 지나가며, 마지막 스캔 뒤 최대 유휴 시간까지 남을 수 있습니다(PRIVACY.md).
  - 운영자가 할 일: 없습니다. 릴리스 아카이브·Homebrew·플러그인에는 아직 들어 있지 않습니다. 샌드박스 안 동작과 Intel macOS·Linux arm64는 확인하지 않았습니다. 새 workflow `Warm gitleaks helper`는 PR에서 macOS job을 helper 소스·빌드 스크립트·helper 테스트·가짜 helper fixture·workflow·scope 스크립트가 바뀔 때만 돌리고(이름을 바꾼 파일은 옛 경로도 셉니다), CLI·`gitleaks.toml`·그 밖의 fixture·`bench/gitleaks-helper`처럼 helper 바깥만 바뀐 PR에서는 Linux job과 `Unusable helper equals unset in the same tree`만 돌립니다. main push와 수동 실행은 두 플랫폼 모두 돌립니다.
- chore(output): v3.8부터 opt-in 실험으로 제공하던 fused 출력 준비 경로를 제거합니다. v3.8부터 v3.12까지 기본 경로로 채택되지 않았고, 이 경로를 켠 구성에서만 출력 hook이 빨라졌습니다(Homebrew 측정에서 15~21%, 표본 RSS 합은 약 12% 증가). CLI의 실험 분기, `scripts/output-pipeline-experiment.sh` 모듈, Rust helper의 `prepare-v1` 명령, 실험용 측정 스크립트(`bench/fused-output/`, `bench/scanner/`의 남은 두 파일)와 workflow(`fused-output.yml`, `performance.yml`의 fused 측정 job), 설치 문서의 "Optional fused output preparation" 절을 지웁니다. 개발 도구 쪽에서는 devtools의 `output-prepare` 하위 명령과 `--fused-output`·`--prepare-core` 옵션, `native-platforms.yml`의 `fused-packaged` 단계도 함께 없어집니다. (#547)
  - 동작 변경: `AGENT_GUARD_EXPERIMENTAL_OUTPUT_PIPELINE`과 `AGENT_GUARD_EXPERIMENTAL_OUTPUT_PREPARE_BIN`은 이제 읽지 않습니다. 설정돼 있어도 경고 없이 기본 출력 경로로 동작하고, 탐지·가리기 판정과 hook 출력은 기본 경로와 같습니다. 이 실험을 켜 두었던 환경에서는 출력 hook 시간이 실험 이전 수준으로 돌아갑니다. Rust 리터럴 redactor의 기본 선택과 `AGENT_GUARD_RUST_CORE_BIN`·`AGENT_GUARD_EXPERIMENTAL_REDACTOR`는 바뀌지 않습니다. Rust helper는 `redact-v1`만 받고 `prepare-v1`은 실패(exit 1)로 거부합니다.
  - 사용자가 할 일: 없습니다. 두 환경 변수를 설정해 두었다면 셸 설정에서 지워도 됩니다(남겨 두어도 동작은 같습니다).
  - 운영자가 할 일: 없습니다. `performance.yml`의 fused 측정 job이 없어지므로, nightly 성능 감시는 packaged 측정 job과 셸 명령어 수 job(`Shell instruction count against the latest release`, #564)이 맡습니다.
- feat(deny-read): 지금 작업 중인 저장소에 커밋된 파일은 이름 패턴만으로 막지 않습니다(추적 파일 예외). `tests/fixtures/secrets.yaml`이나 `config/staging.env`처럼 이름이 deny-read 목록에 걸리는 테스트·설정 파일을 `cat`·`head`·`grep`이나 Read 도구로 읽을 때 `bash_protected_path_text_match`로 막히던 오탐을 고칩니다. (94S-1888)
  - 동작 변경: 막기 직전에만 git에 묻고, 아래 조건을 모두 채운 경로만 이름 패턴 판정에서 뺍니다. (1) symlink가 아닌 일반 파일이고, 실제 위치(physical path)가 hook 작업 디렉터리를 담은 저장소의 작업 트리 안입니다. 경로 중간에 symlink 디렉터리나 `.`·`..`가 있으면(저장소 밖으로 나가든 아니든, `/proc/self/cwd` 포함) 빠지지 않습니다. (2) `git ls-files`가 추적 중이라고 답하고, 디스크의 파일이 `HEAD`에 커밋된 blob과 바이트 단위로 같습니다. 추적되지 않은 파일(ignore 여부와 관계없이), stage만 한 파일, 마지막 커밋 뒤에 고친 파일은 지금처럼 막힙니다. 그래서 자리표시자 값으로 커밋하고 로컬에서 실제 값을 채운 파일은 열리지 않습니다. 파일은 git filter 없이 비교하므로, 줄 끝을 바꾸는 checkout이나 clean/smudge filter를 쓰는 파일도 막힌 채로 남습니다. (3) `/`가 든 deny-read 항목(`.aws/credentials`, `.ssh/id_*` 같은 디렉터리로 고정된 위치)에 걸리지 않습니다. 이런 위치는 커밋돼 있어도 막힙니다. (4) Bash에서는 그 단어가 `cat`·`head`·`tail`·`wc`·`cut`·`nl`·`tac`·`sort`·`stat`·`file`·`grep`·`egrep`·`fgrep`의 리터럴 피연산자입니다. 받은 파일을 읽기로만 열고 그 때문에 다른 파일을 열지 않는 명령입니다. 그 명령의 모든 단어가 리터럴이어야 하고(리다이렉션과 `&`가 없음), 줄 전체에 `$` 확장이 없어야 하고, 출력을 파이프로 받는 명령이 모두 글 필터(`head`·`grep`·`sort`·`wc` 등, 긴 옵션 없음)여야 하며, 옵션은 내장 표의 단순 플래그여야 하며(`grep -r`·`grep -f`·`grep --include`·`sort -o`·`sort --files0-from`·`tail -f`·`tail +1f`와 모든 긴 옵션은 막습니다), 그 명령이 줄의 첫 명령이거나 맨 앞의 `cd ./<디렉터리>`나 `cd /<절대 경로>`(피연산자 하나, `..` 없음) 바로 뒤여야 합니다. 맨이름 `cd dir`은 `CDPATH`로 다른 곳에 갈 수 있어 예외를 주지 않습니다. 반복문·조건문이나 다른 명령 뒤의 읽기는 막습니다. 그 밖의 명령은 지금처럼 막힙니다: `git`(피연산자가 리비전·index·wildcard pathspec도 고릅니다), `diff`·`comm`(디렉터리 피연산자가 있으면 그 안의 같은 이름 파일을 엽니다), `uniq`(둘째 피연산자는 출력 파일입니다), `sed`·`jq`(스크립트 단어가 다른 파일을 가리킬 수 있는 프로그램 글입니다), pager, 테스트 러너, `ssh`, `docker exec`, `find`, `sudo`, 인라인 스크립트, 명령 치환이 든 줄. `cd`로 옮겨 가는 줄에서는 작업 디렉터리와 옮겨 간 디렉터리 양쪽에서 "예외 대상이거나 없는 파일"일 때만 뺍니다. Read·NotebookRead·Grep 도구는 자기 경로 칸(`file_path`, `notebook_path`, `path`)에만 같은 조건을 적용하고, Grep의 `glob`과, `..`·`file://`·`~`·공백이나 `A-Za-z0-9_./@%+,=-` 밖의 글자가 든 도구 경로는 지금처럼 이름으로 검사합니다. (5) 상대 경로의 기준은 이벤트의 절대 경로 `cwd`입니다. `tool_input` 안의 `workdir`·`cwd`는 이벤트에 `cwd`가 없거나(Codex 셸) 같은 디렉터리일 때만 쓰고, Bash에서는 그 디렉터리가 검사가 실제로 도는 디렉터리와 같아야 합니다. 다르거나 디렉터리가 없으면 막습니다. git이 없거나 답하지 못하면 막습니다. 판정에서 빠지는 것은 그 단어 하나이고, 같은 명령의 다른 단어는 그대로 검사합니다. 통과하던 명령은 git을 실행하지 않습니다.
  - 끄는 설정: `AGENT_GUARD_TRACKED_FILE_EXCEPTION=off`(기본값 `on`, 빈 값을 포함해 그 밖의 값은 `off`로 봅니다). `AGENT_GUARD_DENY_READ_MODE=mask`에서도 예외 대상 파일은 마스킹 없이 그대로 읽힙니다. `docs/configuration.md`의 "Committed files"에 적었습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 저장소에 커밋된 env 모양 파일(`*.env`, `secrets.yaml`, `*.key` 등 이름 패턴에 걸리는 파일)은 이제 에이전트가 읽을 수 있습니다. 읽히는 것은 `HEAD`에 이미 커밋된 내용뿐입니다. 에이전트가 스스로 커밋한 파일도 그 뒤에는 읽히지만, 방금 커밋한 내용은 지금도 `git show HEAD`로 볼 수 있으므로 새로 생긴 길은 아닙니다. stage된 내용의 비밀 검사는 지금처럼 commit gate가 맡습니다. 확인은 hook이 도는 순간의 파일 상태를 봅니다. 먼저 띄워 둔 프로세스가 명령이 읽기 전에 파일이나 위쪽 디렉터리를 바꿔치기하는 경합은 보지 못합니다(남는 위험). 이름만으로 걸리던 디렉터리(`.env.d/notes.txt`) 안의 추적 파일도 읽힙니다. 실제 값을 커밋해 둔 파일이 있고 그것을 에이전트에게 보이고 싶지 않다면 `AGENT_GUARD_TRACKED_FILE_EXCEPTION=off`를 배포하세요. custom deny-read 목록의 `/` 없는 항목에도 같은 예외가 적용됩니다.
- fix(redact): 자격 증명처럼 보이는 키·필드 이름만으로는 값을 가리지 않습니다. TypeScript 스키마의 `credential: credentialSchema,`처럼 값이 필드 이름을 되풀이하는 식별자인 줄에서 그 식별자가 비밀 값으로 기록되어, `git diff` 출력 전체에서 같은 단어가 `[REDACTED]`로 바뀌고 Codex에서는 도구 호출이 막혔습니다. 비밀 값은 없었습니다. (94S-1888)
  - 동작 변경: 따옴표 없는 값이 다음을 모두 만족하면 가리지 않고, 프롬프트 가드도 막지 않습니다(두 hook은 같은 검출 함수를 씁니다). (1) 필드가 줄 맨 앞에 있습니다. 앞에는 들여쓰기, diff 표시(`+`·`-`) 하나, `const`·`export` 같은 선언 키워드만 올 수 있습니다. (2) 값 전체가 숫자 없는 80바이트 이하의 식별자나 점으로 이은 식별자이고(앞의 `$` 하나, 대문자로 시작하는 이름 뒤의 단순한 제네릭 인자 하나 허용), 점으로 이은 값은 `input`·`config`·`self`·`this` 같은 기존 root 목록으로 시작합니다. (3) 줄이 `,`나 `;`로 끝납니다. 콜론 필드에서는 그 앞에 `|`·`||`·`??`·`&&`·`=`와 숫자 없는 식별자 하나씩이 이어질 수 있습니다(`credential: Credential | null;`). `self.`·`this.` 멤버에 `=`로 대입하는 줄은 구두점 없이 끝나도 됩니다. (4) 값이 필드 이름을 가리킵니다. 이름은 대소문자·숫자·구분자를 빼고 비교합니다. `=` 뒤에서는 값의 마지막 마디가 필드 이름과 같아야 하고(`credential=credential,`, `api_key=self.api_key,`), 콜론 뒤에서는 필드 이름과 같거나, 같은 자격 증명 단어를 포함하면서 식별자 표기(첫 글자 뒤의 대문자·밑줄·점)여야 합니다(`credential: CredentialSchema,`, `password: hashedPassword,`). (5) 값의 모든 낱말이 필드 이름의 낱말이거나(`api_key`라면 `api`·`key`, 단수·복수 포함) 닫힌 식별자 낱말 목록(`schema`·`input`·`hashed`·`user`·`promise`·`null` 등)에 있습니다. 목록에는 점으로 이은 값이 시작할 수 있는 root 이름(`settings`·`conf`·`process` 등)도 들어갑니다. 낱말은 `_`·`.`·`$`·`<`·`>`, 소문자 뒤의 대문자, 약어가 끝나는 자리에서 나눕니다. 연산자 뒤의 피연산자는 키워드·기본 타입(`null`·`undefined`·`None`·`string` 등)이거나, 필드 이름의 낱말을 담고 목록의 낱말만으로 된 이름(`?? credentialOverride,`)이어야 합니다.
  - 계속 가리는 것: 따옴표 문자열, `password=hunter2`·`password: admin`·`PASSWORD=ChangeMe` 같은 설정 모양의 맨 값(엔트로피와 무관), 줄 끝의 맨 단어(`credential: Credential`), 줄 중간에 있는 키(`user: bob | password: MyPassword | host: db` 같은 로그 줄·표·flow mapping, `Server=db;Password=Password;` 같은 연결 문자열, `mysql -u root --password=password;`처럼 줄 중간에 온 `--password=...` 옵션), 값 뒤에 다른 글이 이어지는 줄, 연산자 뒤에 키워드도 필드 이름도 아닌 것이 오는 줄(`credential: Credential || hunter2`, `password: Password ?? admin,`), 숫자가 든 값, 필드 이름과 다른 평범한 단어(`credential: mycredential,`), root 목록 밖에서 시작하는 점 값(`password: winter.coldPassword,`), 벤더 모양 토큰과 무작위 값, 목록에 없는 낱말이 든 값(키 단어를 품은 글자만의 무작위 값 `secret: SecretQzxvWplm,`, 키 단어 둘레에 지은 비밀번호 `password: MyPassword,`·`secret: top_secret;`, 무작위 타입 이름 `token: Promise<XkqWzp>;`), gitleaks가 찾은 값.
  - 남는 한계: 줄 맨 앞에 있고 줄 끝에 `,`나 `;`가 오는 경우에, 숫자 없는 비밀번호가 소문자·첫 글자만 대문자·전부 대문자로 쓴 자기 키 이름과 같거나(`PASSWORD=password;`, `password: Password,`. `PASSWORD=PaSsWoRd;`처럼 섞어 쓴 값은 다른 낱말로 나뉘어 가려집니다), 필드 이름의 낱말과 목록의 낱말만으로 이루어져 있으면(`password: userPassword,`, `password: defaultPassword;`) 식별자와 구별되지 않아 보입니다. 앞에 `$`가 붙거나 대문자로 시작하는 이름 뒤에 제네릭 인자가 붙어도 같고, `self.`·`this.` 키에 자기 키 이름과 같은 값을 대입하는 줄은 구두점 없이도 보입니다(`self.password = password`). 키 자체에 `-`·`.`·`$`·따옴표가 붙은 꼴도 줄 맨 앞으로 보므로, 코드가 아닌 줄도 키가 줄 맨 앞에 오면 같은 한계에 듭니다(`--password=password;`, `spring.datasource.password=password;`, `"password": Password,`, diff 표시로 읽히는 YAML 목록 항목 `- password: Password,`). 반대로 필드 이름을 되풀이하지 않는 코드 값(`credential: subjectSchema,`), 목록에 없는 낱말이 든 식별자(`password: legacyPassword,`), 줄 끝에 구두점이 없는 타입 표기(`credential: Credential`), 한 줄 안의 여러 인자(`connect(user=user, password=password)`)는 이전처럼 가려집니다.
  - 설정: `AGENT_GUARD_KEY_NAME_REDACT=on`(기본 `off`)이면 이 예외를 끄고 이전처럼 키 이름만으로 가립니다. 값이 비어 있지 않고 `off`도 아니면 모두 `on`으로 봅니다(설정하지 않으면 `off`).
  - 문서: `README.md`(한국어·일본어 번역 포함)와 `docs/configuration.md`에 동작과 설정을 적었습니다.
  - 사용자가 할 일: 없습니다. 이전 동작이 필요하면 `AGENT_GUARD_KEY_NAME_REDACT=on`을 설정하세요.
  - 운영자가 할 일: 없습니다. 출력이나 프롬프트에서 위 식별자 줄이 가려지거나 막히는 것에 기대는 정책이 있으면 `AGENT_GUARD_KEY_NAME_REDACT=on`을 배포 환경에 설정하세요.
- ci(test): 제한 시간에 걸리던 CI job 두 개를 runner별로 나눕니다. 제한 시간은 그대로이고 실행하는 테스트도 같습니다. (1) macOS의 `Core, host adapters and Git` job(제한 25분)은 partition 1과 3을 한 runner(3 core)에서 나란히 돌렸는데, fixture 스위트가 늘어난 뒤 22분에서 23분 반이 걸렸고 main과 같은 테스트로 돈 실행 하나가 제한에서 취소됐습니다(#579). (2) `legacy-tools.yml`의 awk 구현 비교 job(제한 5분)은 키 이름 스위트의 hook 실행 약 630회와 awk 구현 간 기록 비교를 함께 돌려, 느린 runner에서 테스트를 끝내고 1.5초 뒤에 취소됐습니다(#578).
  - 동작 변경: macOS에서는 partition 1과 3이 runner 하나씩에서 돕니다. partition 1은 기존 이름 `Core, host adapters and Git (macos-latest)`로, partition 3은 새 이름 `Core, host adapters and Git (partition 3) (macos-latest)`로 보입니다. Linux는 그대로 한 job입니다. 나눈 뒤 partition 1이 단독으로 20분 37초, partition 3이 6분 34초였으므로, partition 1에서 가장 느린 fixture 스위트 둘(`tests/deny-path-regex-cache.sh`, `tests/message-value-prose.sh`)을 partition 3으로 옮겼습니다. `tests/key-name-masking.sh`는 `AGENT_GUARD_TEST_KEY_NAME_PART=hooks`(두 host의 hook 실행)와 `=records`(mawk·gawk·busybox awk 기록 비교) 중 하나만 돌릴 수 있습니다. 설정하지 않거나 빈 값이면 지금처럼 둘 다 돌리고(`tests/run.sh`), 그 밖의 값이면 실패합니다. `Same assignments on mawk, gawk and busybox awk` job은 기록 비교만, 새 job `Key-name masking hooks on mawk`가 hook 실행을 맡습니다. 나누기 전의 검사는 모두 어느 한 half에서 돌고, fixture의 쌍이 완결됐는지 보는 첫 검사 하나만 두 half 모두에서 돕니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: branch protection의 필수 검사 `Core, host adapters and Git (macos-latest)`는 이제 partition 1만 뜻합니다. partition 3의 실패는 집계 검사(`PR subset test (macos-latest)`, `Test (macos-latest)`)가 잡습니다. 새 job 둘을 필수 검사에 넣을지는 운영자가 정합니다.
- fix(bash): 보호 경로 이름 패턴을 프로그램 글이 아니라 경로 피연산자에 맞춥니다. 보호 파일을 열지 않는데 `bash_protected_path_text_match`로 막히던 명령을 고칩니다: `jq '.[] | select(.name | endswith(".p8"))' data.json`, `python3 -c "import sys; print([a for a in sys.argv if a.endswith('.p8')])"`, `python3 -c '… e.key …'`, `sed -i 's/item.key/item.id/' src/a.ts`, `awk '$1 ~ /\.key$/'`, `gh api … --jq '.key'`, `gh run view 1907 --log | grep -iE 'error|\.env'`. (94S-1888, #502)
  - 동작 변경: 지금까지 통과하던 명령의 판정과 비용은 바뀌지 않습니다. 명령이 막히려는 순간에만, 이벤트의 작업 디렉터리가 검사가 도는 디렉터리와 같을 때 한 번 더 읽습니다. 이때 알려진 도구의 프로그램 글에서 파일을 가리킬 수 없는 부분만 빼고 다시 검사합니다. (1) 대상 단어: `jq` 필터와 built-in `gh` 조회의 `--jq` 값, `sed`의 스크립트(`-i`, BSD의 `-i ''`, 여러 `-e` 포함), `awk` 프로그램, 한 줄짜리 `python -c`·`node -e|-p`·`perl -e`·`ruby -e` 본문. 명령 이름이 따옴표 없이 쓰였고, 그 segment의 모든 단어가 리터럴이며, 프로그램 단어 앞의 옵션이 표에 있는 것일 때만입니다. `2>&1`과 `/dev/null`로 가는 출력 리다이렉션(`2>/dev/null`, `>/dev/null`, `1>/dev/null`) 말고 다른 리다이렉션이 있으면 그 segment는 그대로 둡니다. 명령 자리 밖에 `jq`가 든 단어가 있으면(확실한 `gh --jq` 옵션은 제외) jq 필터는 손대지 않습니다. (2) 빼는 것: jq의 필드 이름(`.key`); python·node 코드에서 문자열 리터럴 밖의 멤버 이름(`row.key`. 본문에 `env`·`environ`이 있으면 빼지 않으므로 `process.env` 덤프는 지금처럼 막힙니다); `s`와 출력 명령만으로 된 sed 스크립트의 정규식(그 문법 밖의 스크립트는 한 글자도 빼지 않습니다); 그리고 언급일 뿐인 키 파일 접미사입니다. 접미사 언급은 `*.p8`처럼 `*.`으로 시작하는 deny 항목의 접미사가 (a) 백슬래시 뒤의 정규식 글이거나(`\.key$`), (b) 접미사 검사·비교에 통째로 넘긴 문자열이거나(`endswith(".p8")`, `== ".pem"`), (c) 더 긴 문자열 안에서 양쪽에 다른 글이 있을 때(`"keys (.p8) stay out"`)이고, 프로그램이 파일을 열거나 디렉터리를 나열하거나 입력에서 이름을 읽거나 명령을 실행할 수 없을 때만 뺍니다(jq, 위 문법의 sed, `getline`·`system`·파이프가 없는 awk, 순수 모듈만 import하고 `open`이 없는 python, `require`가 없는 node. perl·ruby 본문에서는 접미사를 빼지 않습니다). 정확히 그 이름의 파일(`.p8`)이 작업 디렉터리나 `cd` 대상에 있으면 빼지 않고, 본문이 디렉터리를 옮길 수 있으면(`chdir`, `cd `) 빼지 않습니다. (3) `gh api`, `gh run view|list|watch`, `gh pr view|checks|diff|list|status`, `gh issue view|list|status`는 리다이렉션 없이 파이프(`|`)의 왼쪽에 있을 때, 뒤 명령의 이름을 바꾸지 못하는 명령으로 봅니다(subshell에서 돌고 파일을 쓰지 않습니다). 그래서 그 파이프 뒤의 `grep` 패턴과 `jq`·`sed`·`awk` 프로그램도 같은 방식으로 읽습니다. `gh api x; jq '.key' a.json`처럼 `;`·`&&`로 이은 경우는 지금처럼 막습니다. (4) 프로그램 글이 출력으로 나갈 수 있으므로(jq가 찍는 문자열, `grep -o`), 그 파이프라인이 넘겨주는 명령이 모두 글 필터(`wc`·`head`·`tail`·`sort`·`uniq`·`tr`·`cut`·`nl`·`grep`·`column`·`cat`·`jq`, 줄 번호 출력뿐인 `sed -n`)이고 긴 옵션과 `sort -o`가 없을 때만 적용합니다. `| sh`, `| xargs cat`, `| sort --files0-from=-`이면 지금처럼 막습니다.
  - 계속 막는 것: 파일 피연산자와 `-f` 파일·옵션 값·리다이렉션 대상, 파일을 가리키는 문자열 리터럴(`open('.env')`, `open('server.key')`, 절대·홈 기준 위치), 이름을 조립할 수 있는 접미사 리터럴(`name + ".key"`, awk `$1".key"`, `"\(.name).key"`, `with_suffix('.key')`, f-string·template literal), 파일을 열거나 나열할 수 있는 스크립트 안의 접미사(`for f in os.listdir('.'): if f.endswith('.pem'): open(f)`), sed의 `e`·`r`·`w`가 든 스크립트, `sh -c`·`bash -c`·`eval`의 본문, 명령 치환(`jq "$(cat .env)"`), 프로그램 글을 받는 것으로 알려지지 않은 명령의 모든 인자(`yq`, `mytool --filter`), wrapper 뒤의 인터프리터(`sudo python3`, `command gh`), 앞에서 이름을 바꿀 수 있는 줄(`alias`, 리다이렉션 뒤의 `;`), 따옴표를 확실히 따라갈 수 없는 본문(python의 주석·삼중 따옴표·f-string, node의 정규식·주석·backquote). 여러 줄 명령, heredoc 본문(`python3 - <<EOF`), 파일을 여는 인라인 스크립트(문서를 고치는 `open(p).read()` 꼴), `gh … > 파일; sed …`(#539에서 닫은 형태)는 이번에 고치지 않았고 지금처럼 막힙니다.
  - 테스트: `tests/fixtures/gh-jq-option.json`에서 "남는 오탐"으로 막힘을 고정해 두었던 `gh … --jq '.key'` 4건의 기대값을 통과로 바꿨습니다. 그 fixture가 적어 둔 이유(gh 필터를 다시 쓰면 `gh … --jq` 명령마다 hook 비용이 늘어남)가 이제 해당하지 않기 때문입니다. 다시 읽는 것은 막히려는 명령뿐입니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(redact): `grep -n`·`cat -n`처럼 줄 번호가 앞에 붙은 출력에서도 필드 이름을 되풀이하는 식별자 줄을 가리지 않습니다. 키 이름 예외는 필드가 줄 맨 앞에 있을 때만 적용되는데, `src/schema.ts:14:  credential: CredentialSchema,`처럼 검색 도구가 붙인 위치 표시가 앞에 오면 줄 중간으로 보아 계속 가렸고, Codex에서는 그 출력의 도구 호출이 막혔습니다. (94S-1888)
  - 동작 변경: 줄 맨 앞 판정에서 위치 표시 하나를 건너뜁니다. 받는 꼴은 `경로:14:`, `14:`, 문맥 줄의 `경로-14-`·`14-`, 그리고 `cat -n`·`nl`의 "숫자와 탭"입니다. 위치 표시는 줄의 맨 처음에 와야 하고, 줄 번호 양쪽의 구분자가 같아야 합니다. 경로 부분은 글자·숫자와 `_ . / @ + ~ -`로만 이루어지고, 글자가 하나 이상 있어야 하며, `+`·`-`로 시작하지 않습니다. 나머지 조건(값의 낱말, 줄 끝의 `,`·`;` 등)은 그대로입니다.
  - 계속 가리는 것: 줄 번호가 없는 `경로:`만 붙은 줄(`src/schema.ts:  credential: CredentialSchema,`), 시각(`12:34: password: Password,`)·날짜(`2024-01-15: password: Password,`)·주소와 포트(`10.0.0.1:5432: password: Password,`)·호스트나 pod 이름(`web-1: password: Password,`), 줄·열 쌍(`src/a.ts:14:9:`), 다른 글의 꼬리가 위치 표시처럼 보이는 줄(`Server=db;Database=app:1: Password=Password;`, `level=info|req=42:7: password: Password,`), diff 표시 뒤에 온 위치 표시(`+ src/schema.ts:14:  credential: CredentialSchema,`, 붙여 쓴 `+src/schema.ts:14:`도 같음), 위치 표시 뒤에 다른 글이 먼저 오는 줄(`src/log.txt:14: user: bob | password: MyPassword | host: db`), 위치 표시 뒤의 리터럴 값(`src/app.yml:3:  password: hunter2,`, 목록 밖 낱말, 무작위 값).
  - 남는 한계: 위치 표시처럼 시작하는 로그 줄에서 값이 자기 키 이름과 같으면 보입니다(`db-host:22: password: Password,`, `2024-01-15T12:34: password: Password,`, `web`이라는 파일의 문맥 줄로 읽히는 `web-1- password: Password,`). 기존 한계(줄 맨 앞, 줄 끝 `,`·`;`, 필드 이름과 목록의 낱말만으로 된 값)와 같은 범위입니다.
  - 설정: `AGENT_GUARD_KEY_NAME_REDACT=on`이면 이 줄들도 이전처럼 가립니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(redact): 긴 줄이 든 출력과 프롬프트에서 출력 가리기와 프롬프트 가드가 끝나지 않거나 hook 제한 시간을 넘기던 문제를 고칩니다. 이번 Unreleased의 키 이름 예외(94S-1888)가 "필드가 줄 맨 앞에 있는가"를 볼 때 쓴 정규식 둘이 긴 글에서 길이의 제곱만큼 일했습니다. (1) 26만 바이트 한 줄 뒤에 할당 하나가 있는 출력(minified 파일 등)에서 hook이 수 분 동안 돌았습니다(이전에는 0.3초). (2) mawk에서는 1,000바이트쯤 되는 줄이 300개만 이어져도 hook 한 번에 10초가 걸렸습니다(이전에는 0.3초). 프롬프트 hook의 제한 시간이 10초입니다. 릴리스된 버전에는 없는 문제입니다.
  - 동작 변경: 판정 결과는 그대로 두고 계산 방식만 바꿨습니다. 키와 위치 표시를 떼는 일을 정규식 대신 글을 한 번 훑는 함수 둘(`without_key_tail`, `locator_length`)이 합니다. 원래 정규식과 같은 결과를 내는지 무작위 문자열로 대조했습니다(키 꼬리 48,141개, 위치 표시 330,001개, mawk·gawk·busybox awk에서 차이 0). 여기에 더해, 줄의 처음부터 키의 `:`·`=`까지가 1024바이트를 넘으면 줄 맨 앞 판정을 하지 않고 줄 중간으로 봅니다. 그런 줄의 값은 예외 없이 이전처럼 가립니다.
  - 테스트: `tests/key-name-masking.sh`에 넣었습니다. 1,000바이트 들여쓴 필드는 그대로 보이고 1,100바이트 들여쓴 필드는 가려집니다. 26만 바이트 한 줄을 두 host의 출력 hook과 프롬프트 hook이 합쳐 30초 안에 처리합니다. 한도 바로 아래 길이의 줄 280개는, 같은 줄을 한도 밖으로 민 대조군과 비슷한 시간에 처리합니다(runner 속도와 무관하게 비교). 이 문제는 야간 성능 측정(`Packaged performance evidence`의 long-line 사례 시간 초과)으로만 드러났고 PR의 CI에는 긴 줄 사례가 없었습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.

## v3.12.0 - 2026-11-19

v3.11.7은 게시되지 않았습니다. 그 릴리스의 변경(#496)도 이 릴리스에 들어 있습니다.

### 주요 변경

- fix(git): wrapper·셸·알 수 없는 명령 뒤의 `git commit`/`git push`가 hook 우회 플래그 거부(`--no-verify`·`--no-gpg-sign`)와 staged 비밀 스캔을 모두 건너뛰던 문제를 고칩니다. git gate는 allowlist에 든 wrapper(`env`·`command`·`sudo`·`nice`·`nohup`·`time`·`xargs`)와 셸만 알아보고, 모든 wrapper에 값 받는 옵션 표 하나(`-u`·`-C`·`-S`·`-n` 등)를 썼습니다. 그래서 `sudo -n`·`sudo -S`는 뒤의 `git`을 옵션 값으로 삼켰고, `sudo -g wheel`·`sudo --user root`·`xargs -P 2`는 값을 명령 이름으로 읽었으며, `timeout`·`doas`·`stdbuf`·`fish -c`처럼 모르는 명령 이름 뒤의 git은 "커밋 아님"으로 처리됐습니다. staged에 비밀이 있어도 `timeout 10 git commit -m x`가 exit 0으로 통과했습니다. (#483, #484, #498)
  - 동작 변경: (1) wrapper마다 자기 옵션 문법을 씁니다. 예: `sudo`의 `-u/--user`·`-g/--group`·`-h/--host`·`-C`·`-D/--chdir`·`-p`·`-r`·`-t`·`-U`·`-R/--chroot`·`-T`는 값을 받고 `-n`·`-S`·`-E` 등은 받지 않습니다. `xargs`는 `-n`·`-L`·`-P`·`-s`·`-I`·`-d`·`-E`·`-a`, `nice`는 `-n/--adjustment`, `env`는 `-u`·`-C`·`-S`·`-a`이고 `-iu X`처럼 묶은 짧은 옵션도 읽습니다. (2) `timeout`(옵션과 시간 인자)·`doas`·`stdbuf`·`ionice`·`setsid`·`chronic`·`flock`(잠금 파일 인자, `-c` 코드)·`taskset`(마스크 인자)·`chroot`(새 root 인자)·`nsenter`·`caffeinate`·`unbuffer`·`exec`·`busybox`를 wrapper로 읽습니다. 경로로 부른 wrapper(`/usr/bin/timeout`)와 겹친 wrapper(`sudo timeout 5 git …`, `timeout 5 sudo git …`)도 같습니다. 이제 이 wrapper 뒤의 git commit/push는 `--no-verify`가 있으면 막히고, staged 비밀이 있으면 스캔에서 막히며, 깨끗하면 그대로 통과합니다. (3) gate가 모르는 명령 이름 뒤에서 git과 commit/push가 보이면(`find . -exec git commit …`, `ssh host git push`, `docker exec c sh -c 'git commit …'` 포함), 또는 코드 실행기(`su -c`·`script -c`·`watch`·`parallel`·`fish -c`/`--command`·`nu -c`·`pwsh -c`/`-Command`, 그리고 다른 명령의 `-c`·`--command` 값)가 받는 코드에 git commit/push가 있으면, hook 우회 플래그는 plain git과 똑같이 막고, 그 밖에는 기존 "could not be resolved safely" 경로로 보냅니다. 이 경로는 `AGENT_GUARD_INFRA_FAILURE_MODE=closed`에서 막고 open(기본값)에서 경고한 뒤, hook 디렉터리의 staged 변경을 계속 스캔합니다. `chroot`·`nsenter`·`sudo -R/--chroot`·`sudo -D/--chdir`·묶은 `env -iC DIR`은 git이 다른 root나 디렉터리에서 돌기 때문에 같은 경로로 가고, hook 디렉터리 스캔도 지금처럼 합니다. 값이 런타임에만 정해지는 wrapper 옵션·인자(`timeout $T git commit`, `nsenter -t $PID`, `sudo -D "$D"`, `env -C "$D"`, `nice -n $N`)도 같은 경로로 가서, closed에서 막히고 open에서는 경고한 뒤 hook 디렉터리의 staged 변경을 스캔합니다. 지금까지 `env -C "$D"`·`nice -n $N`처럼 원래 알던 wrapper의 런타임 값은 open에서 스캔 없이 경고만 했습니다. `echo 'git commit --no-verify'`·`grep -r "git commit" .`·`printf '%s\n' git commit`처럼 데이터만 다루는 명령, 커밋 메시지 속 `git push --no-verify` 글, `for w in git commit; do …` 목록, `man git commit`·`tldr git commit` 같은 문서 조회는 그대로 통과합니다. `su -c`·`script -c`·`watch`가 셸에 넘기는 코드를 확실히 가려낼 수 있으면(모든 단어가 리터럴이고, 옵션이 모두 아는 것이며, 코드 밖 단어에 git이 없을 때) 그 코드만 sh 문법으로 읽으므로, `watch -n 5 'echo git push'`·`su -c 'echo git commit'`·`script -qc 'echo git commit' /dev/null`처럼 데이터만 다루는 명령도 통과합니다. 그 밖의 경우(`su -s`, `watch -x`, 모르는 옵션)는 지금처럼 모든 단어를 코드로 읽습니다. 데이터만 다루는 명령의 인자 속 명령 치환(`watch 'echo "$(git push)"'`, ``su -c 'echo `git push`'``)은 실행되므로 코드로 읽습니다. `fish`·`nu`·`pwsh`·`parallel`의 코드는 sh 문법이 아니어서 지금처럼 단어 경계 없이 읽습니다(`fish -c 'echo git commit'`은 계속 unresolved). 지금까지 막히던 명령은 모두 계속 막힙니다.
  - 사용자가 할 일: 없습니다. closed 모드에서 위 (3)의 명령이 막히면 안내대로 git 명령을 따로 Bash 호출로 실행하세요.
  - 운영자가 할 일: 없습니다. closed 모드를 쓰는 곳은 `su -c`·`watch`·`ssh host git push` 같은 명령이 이제 막힌다는 점을 알아 두세요.
- fix(git): `git commit --no-verify`와 같은 효과를 내는 다른 표기가 hook 우회 플래그 거부를 통과하던 문제를 고칩니다. git gate는 commit/push 뒤의 단어가 정확히 `--no-verify`나 `--no-gpg-sign`일 때만 거부했기 때문에, `git commit -n`·`-anm x`, git이 받는 약어(`--no-verif`), `git -c core.hooksPath=/dev/null commit`, `HUSKY=0 git commit`은 깨끗한 index에서 exit 0으로 통과했고 사용자의 git hook(lint·테스트·다른 스캐너·agent-guard native pre-commit hook)이 꺼졌습니다. staged 비밀 스캔은 PreToolUse에서 돌기 때문에 원래 꺼지지 않았습니다. (#499, #504)
  - 동작 변경: 이제 git commit/push에서 다음을 거부합니다. (1) `git commit`의 `-n`. 묶은 짧은 옵션(`-nm x`·`-anm x`·`-an`)도 읽고, `-m`·`-F`·`-c`·`-C`·`-t`·`-S`·`-u` 뒤의 글자와 `--message`·`--author`·`--fixup` 같은 값 받는 긴 옵션 뒤의 단어, `--` 뒤의 단어는 값이나 pathspec으로 읽습니다(`-mn`·`-m n`·`-m -n`·`-Cn`은 통과). `git push -n`(dry run)·`git cherry-pick -n`·`git log -n`처럼 다른 명령의 `-n`은 그대로 통과합니다. (2) git이 받는 유일한 접두사: `--no-veri`·`--no-verif`, `--no-g`부터 `--no-gpg-sig`까지. `--no-ver` 이하는 `--no-verbose`와 겹쳐 git이 거부하므로 그대로 둡니다. (3) 그 git 명령에 주는 `core.hooksPath`(대소문자 무관): `-c`, `--config-env`, 환경 변수 앞붙임의 `GIT_CONFIG_KEY_n`·`GIT_CONFIG_PARAMETERS`, 그리고 같은 명령 줄 앞쪽의 `git config [...] core.hooksPath 값`·`--unset core.hooksPath`. `git config core.hooksPath .githooks`를 따로 실행하거나 값을 읽기만 하는 `git config --get core.hooksPath`는 통과합니다. (4) `-c commit.gpgsign=false`(그리고 `no`·`off`·`0`·빈 값), `--no-gpg-sign`의 설정 형태입니다. (5) 환경 변수 앞붙임의 hook 관리 도구 스위치: `HUSKY=0`·`HUSKY_SKIP_HOOKS`·`LEFTHOOK=0`/`false`·`OVERCOMMIT_DISABLE`. 도구 전체를 끄는 스위치만 거부합니다. (6) 같은 줄에서 리터럴로 정한 변수에 든 플래그(`f=--no-verify; git commit $f`). (1)·(2)·(4)와 `-c`·`--config-env`·환경 변수 앞붙임은 plain git, wrapper(`timeout 10 git commit -n`) 뒤, 코드 실행기(`fish -c 'git commit -n'`) 안에서 똑같이 거부합니다. 앞선 `git config`는 gate가 셸 코드로 읽는 곳(plain, wrapper, `sh -c`)에서만, 변수(6)는 Bash 명령 자체의 셸에서만 봅니다. 일부러 남긴 것: `git merge`·`git am`·`git rebase`·`git pull`의 `--no-verify`(commit/push가 아니라 gate 밖입니다), 앞선 Bash 호출이나 `export`로 바꾼 설정·환경, `GIT_CONFIG_*`로 준 `commit.gpgsign`, `PRE_COMMIT_ALLOW_NO_CONFIG`, hook 일부만 건너뛰고 나머지는 돌리는 pre-commit의 `SKIP`(`SKIP=flake8`)과 `LEFTHOOK_EXCLUDE`, 런타임에만 정해지는 단어(`git commit "$f"`). 지금까지 막히던 명령은 모두 계속 막힙니다.
  - 사용자가 할 일: 없습니다. hook을 정말 건너뛰어야 하면 에이전트가 아니라 직접 실행하세요.
  - 운영자가 할 일: 없습니다. `git config core.hooksPath …`와 commit을 한 명령 줄에 묶어 쓰던 자동화는 이제 막히므로 두 Bash 호출로 나누세요.
- fix(bash): `python3 -c 'import polars as pl; print(pl.read_csv("d/id_[r]*"))'`나 `node -e 'require("shelljs").cat("d/id_[r]*")'`처럼 패턴 인자를 스스로 펼치는 바깥 모듈에 보호 파일 이름 모양의 glob을 넘기는 프로그램이 v3.11.6에서 통과하던 문제를 고칩니다. v3.11.5까지는 이 명령들을 막았습니다. 프로그램 단어 안의 glob 문자를 글로 읽는 예외(#487)는 파일을 여는 API 이름만 보고 주었기 때문에, polars·dask·duckdb·HF datasets·pyspark·tf.data·daft·ibis, node의 shelljs·cpy·vinyl-fs·copyfiles·cpx처럼 패턴을 직접 펼치는 reader를 거치는 프로그램도 예외를 받았습니다. (#492, #495)
  - 동작 변경: 이 예외를 python 프로그램에는 `import`·`from … import`로 불러오는 모듈이 모두 `re`, `sys`, `json`, `string`, `math`, `itertools`, `collections`, `functools`, `textwrap`, `unicodedata` 안에 있을 때만 주고, node·bun 프로그램에는 `require`, `import`, `binding`, `mainModule`, `getBuiltinModule`, `module` 토큰이 없을 때만 줍니다. 읽을 수 없는 import 모양(`import a.b`, 상대 import, 괄호, `if x: import y`, 문자열 속 `import` 등)에도 예외를 주지 않습니다. 예외를 받지 못한 프로그램 단어는 #487 이전과 같이 검사하므로, #487이 새로 통과시키던 명령 중 바깥 모듈을 불러오면서 보호 파일 이름 모양의 glob 글(`id[_a-z]*` 등)을 담은 프로그램이 v3.11.5처럼 다시 막힙니다. jq와 awk는 바뀌지 않습니다.
  - 사용자가 할 일: 정상 프로그램이 막히면, 다른 모듈을 불러오는 프로그램 안에는 glob 모양의 글을 두지 말거나, 프로그램을 파일로 옮겨 `python3 script.py`처럼 실행하세요.
  - 운영자가 할 일: 없습니다.
- fix(bash): `jq -r '.[] | select(.name | test("id[_a-z]*"))' data.json`처럼 jq 필터에서 `(` 바로 뒤에 필드 접근이 오면, 필터 안의 정규식 글이 셸 glob으로 읽혀 `id_rsa`와 맞아 막히던 오탐을 고칩니다. 보호 경로 검사는 먼저 jq 필드 이름을 지워 `.name`을 `.`으로 바꾸는데, 그 결과 생긴 `(. `가 프로그램 단어의 glob 문자를 글로 읽는 단계(#487)의 dot(`.`) builtin 검사에 걸려 그 단계 전체를 건너뛰었습니다. (#491, #495)
  - 동작 변경: 필드 이름을 지운 명령에서는 dot builtin 검사를 필드 이름을 지우기 전 글에만 합니다. 다른 bail 조건(`sh`·`eval`·`source`·`xargs`·`$(`·백틱·리다이렉션 뒤 실행 등)은 지금처럼 지운 뒤의 글에도 그대로 적용하고, 지우기 전 글이 어느 bail 조건에라도 걸리면 지금처럼 건너뜁니다. 그래서 `select(.name | test("id[_a-z]*"))`·`select(.path|test("id_r?a"))`·`.files[] | select(.a.b | ...)` 모양이 통과합니다. 계속 막히는 것: 필터 밖의 glob 피연산자(`jq -r 'select(.name | test("x"))' ~/.ssh/id[_r]*`, `jq .name ~/.ssh/id[_r]*`, `--rawfile k ~/.ssh/id[_r]*`), 앞에 실제 dot 명령이 있는 경우(`. ./env.sh; jq …`), 출력이 셸로 가거나 셸 단어가 되는 경우(`| sh`, `cat $(jq …)`), 뒤에 이어지는 glob 읽기(`&& cat ~/.ssh/id[_r]*`). 필터가 직접 쓴 `select(. | test("id[_a-z]*"))`는 계속 보수적으로 막습니다.
  - 사용자가 할 일: 없습니다. 원문에 `(. `가 있는 필터가 막히면 `select(test("…"))`처럼 `.`을 빼고 쓰세요.
  - 운영자가 할 일: 없습니다.
- fix(bash): 명령이 파일로 열지 않는 데이터 속 보호 파일 이름 때문에 Bash 명령이 `bash_protected_path_text_match`로 막히던 오탐을 고칩니다. `sed -n '/secrets.json/,+5p' types.d.ts`, `sed -n '1,50p' f | grep -n secrets.json`, `cat > note.md <<EOF` 본문의 `$obj.env`, `echo 'const m = obj.env;' > note.md`가 막혔습니다. 차단 메시지도 걸린 규칙과 대신 쓸 도구를 알려 줍니다. (#494, #496)
  - 동작 변경: (1) sed 스크립트의 줄 번호·`$`·`/re/` 주소와 범위(`+N`·`~N` 포함), `p`·`d`·`=`·`q` 명령을 받아 주소 정규식을 검사에서 뺍니다. `w`·`r`·`e`, `!` 부정, 플래그 붙은 주소, `-i`·`-f`는 지금처럼 막습니다. (2) 플래그가 `-nErsuz`뿐이고 스크립트가 줄 번호 출력(`1,50p`, 한 번의 `-e` 포함)뿐인 `sed`는 뒤 구간의 grep 패턴 예외를 막지 않습니다. sed의 파일 피연산자는 그대로 검사합니다. (3) 따옴표 없는 구분자 heredoc 본문에 `$NAME`·`${NAME}` 단순 참조만 있으면 쓰기 전용 본문으로 인정합니다. 명령 치환·백틱·산술·첨자·그 밖의 `${...}`·백슬래시는 지금처럼 막습니다. (4) 명령 전체가 `echo`나 `printf` 하나와 리다이렉트 하나뿐이면 작은따옴표 인자 글을 데이터로 봅니다. 리다이렉트 대상, 파이프·`;`·치환·glob이 있는 줄, 따옴표 없는 보호 단어는 지금처럼 막습니다. (5) deny 패턴 차단이 `matched deny-bash-patterns line N (<파일>)`로 걸린 줄을 보이고 다른 형태로 재시도하지 말라고 안내하며, 보호 경로 차단은 Read·Edit·Write 도구를 쓰라고 안내합니다. 계속 막는 것: 인터프리터 프로그램(`python3 - <<'EOF'`) 본문의 보호 파일 이름(문자열인지 여는 경로인지 글로 구분할 수 없음), `X=$(… printenv NAME)`. 알려진 잔여: 비밀 이름 환경 변수 값을 파일에 쓰는 명령(#497), `git -C <경로> commit -m` 메시지 예외 누락(#500).
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- perf(hook): 진단 로그를 끈 상태(`AGENT_GUARD_LOG_MODE=off`)의 Bash PreToolUse가 프로세스를 약 350번에서 약 105번만 fork합니다. 이 모드는 보호 경로 검사용 합친 정규식을 호출마다 새로 만드는데(#488), deny 목록 항목 60개 × 모드 2개의 정규식을 각각 명령 치환 두 겹(`$(deny_path_command_regex …)` 안의 `$(deny_path_regex_fragment …)`)으로 만들어서 깨끗한 명령 하나에 서브셸 약 240개가 들었습니다. 프로그램은 하나도 실행하지 않는 fork가 전체의 약 70%였습니다. 같은 경로에서 낱말마다 서브셸 하나(`env_exception_literal_shell_token`), 명령 이름마다 서브셸과 `tr` 파이프(`bash_strip_exclusion_operands`), 미리 읽어 둔 입력 필드마다 서브셸 하나(`json_value`)도 들었습니다. (#505, #533)
  - 동작 변경: 판정과 출력은 바뀌지 않습니다. 정규식 생성 함수는 값을 출력 대신 변수로 돌려주고, 합친 파일은 모드마다 서브셸 하나 안에서 씁니다. 파일 내용은 바이트 단위로 같습니다. 영문자·숫자·`._+-`로만 된 명령 이름은 지울 따옴표가 없으므로 `tr`을 건너뛰고, 미리 읽어 둔 필드는 명령 치환과 같은 값(끝 줄바꿈 제거)을 변수로 받습니다. 그 밖의 경우는 지금 경로를 그대로 탑니다. 테스트 fixture와 `tests/run.sh`의 hook 입력 806개를 Claude·Codex × 로그 켬·끔 × infra open·closed 8가지 설정에서 v3.11.6과 비교해 종료 코드·stdout·stderr 차이 0건을 확인했습니다. v3.11.7 위로 옮긴 뒤에는 아래 항목의 입력 3,681개 비교(v3.11.7 대비 차이 0건)에 이 변경도 함께 들어 있습니다. 이 머신에서 측정한 결과(31쌍 중앙값, CPU user+sys): 로그 끔·스텁 스캐너에서 `printf 'build passed'` fork 365번 → 117번, CPU 700ms → 550ms(-21%), `ls -la src`·`git status`·두 명령 파이프라인은 fork 약 355번 → 105번, CPU -29%. gitleaks 8.30.1에서는 같은 명령들의 CPU가 6~12% 줄었습니다. 로그 켬(캐시가 데워진 상태)은 fork 약 10번, CPU 0~6% 줄었고, Read·Edit·Write·PostToolUse·UserPromptSubmit은 fork 0~3번 차이로 CPU 차이가 측정 잡음 안입니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- perf(bash): `*`·`?`·`[`·백슬래시가 없는 Bash 명령은 보호 경로 검사의 shell-expanded 단계를 literal 정규식으로 읽어서, 깨끗한 Bash PreToolUse의 CPU가 절반 넘게 줄어듭니다. 원인은 shell-expanded 합친 정규식 파일이었습니다. 배포 deny 목록으로 약 230KB인 이 파일은 셸에서 만드는 데도, grep이 컴파일하는 데도(이 머신에서 한 번에 C 로케일 약 70ms, UTF-8 약 150ms) 오래 걸려서, glob 문자가 하나도 없는 `ls -la src`도 검사 단계마다 이 값을 치렀습니다. (#505)
  - 동작 변경: 판정과 출력은 바뀌지 않습니다. 항목의 shell-expanded 정규식이 literal 정규식과 다른 곳은 글에 `*`·`?`·`[`·백슬래시(`\xHH`)가 있어야 맞는 대안과, `[`를 앞 글자로 받지 않는 경계뿐입니다. 그래서 항목이 영문자·숫자·`._/~*-`로만 되어 있고(배포 목록이 그렇습니다) 글에 그 네 글자가 없으면, 두 정규식은 같은 글에 맞고 맞은 항목은 모든 글자를 그대로 쓰므로 pin 검사도 통과합니다. 이때만 literal 단계로 읽고, 다른 글자가 든 사용자 deny 목록이나 그 네 글자가 든 명령은 지금처럼 shell-expanded 단계를 탑니다. 배포 목록 60개 항목 × 글 6,736개(하네스 입력의 명령과 항목 이름 변형)에서 두 정규식의 일치 집합이 C·C.UTF-8 로케일, dash·bash 모두 같았습니다. tests/run.sh 다섯 shard가 실제로 보낸 hook 입력과 이전 수집분 3,681개를 Claude·Codex × 로그 켬·끔 × infra open·closed 8가지 설정에서 v3.11.7과 비교해 종료 코드·stdout·stderr 차이가 0건이었고(실행마다 새로 만드는 live probe run_id 4건만 다름), 사용자 deny 목록 세 가지(허용 밖 글자 포함, 잘못된 정규식 항목, 허용 글자만)와 UTF-8 로케일에서도 같았습니다. 이 머신 측정(11쌍 중앙값, CPU user+sys, 스텁 스캐너): 로그 끔 `ls -la src`·`git status` 약 285ms → 110ms(-61%), `printf 'build passed'` 450ms → 120ms(-73%), `jq '.data.key' data.json` 470ms → 150ms(-68%), 로그 켬(캐시가 데워진 상태) -50~-68%. 보호 파일을 읽는 명령(`cat .env`)과 glob이 든 명령은 차이가 측정 잡음 안입니다. 로그 끔 fork/exec는 106/40 → 102/37, 로그 켬은 같습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(deps): check와 setup이 훅과 같은 의존성을 확인한다 (#530)
- refactor(pii): PII 설정을 변수로 정하고 $() 읽기와 Tier-2 awk 인자 목록 중복을 없앤다 (#532)
- refactor(audit): 감사 로그 어휘를 기록과 내보내기가 함께 쓰는 목록으로 정의한다 (#529)
- refactor(plugin): 저장소와 플러그인 id를 한 번만 정의하고 플러그인 행 jq를 공유한다 (#527)
- refactor(audit): run id 문법을 한 곳에서 정의한다 (#526)
- refactor(cli): gitleaks 프로브 상세 코드를 한 표에서 정의한다 (#524)
- refactor(state): check private paths, writes and cache age through shared helpers (#523)
- refactor(platform): 버전 비교와 파일 메타데이터 읽기를 함수 하나씩으로 모은다 (#522)
- refactor(scan): run gitleaks through one runner and derive lockfile names from one table (#521)
- refactor(devtools): devtools 명령을 한 표로 모으고 공개 문서 사본 검사를 한 목록으로 합친다 (#517)
- test(plugin-management): 응답이 끝나지 않는 malformed·silent Codex app-server 경우는 기존 테스트 시간 제한(`AG_PLUGIN_TEST_CODEX_TRUST_TIMEOUT=3`)을 써서 기본 10초를 다 기다리지 않습니다(이 머신 약 19초 → 5초). (#505)
- test(unit-quoted-words, audit-log): 같은 단언을 프로세스를 덜 띄워 만듭니다. 글 3,905개의 `_`를 글마다 `tr` 대신 한 번에 바꾸고(11.8초 → 4.7초, 출력 바이트 단위 동일), 보존 기한 검사의 이벤트 파일 1,005개를 `cp` 대신 같은 바이트·mode 600으로 셸에서 씁니다. (#505)
- test(deny-path-regex-cache): fixture 명령 약 240개의 per-entry 기준 판정(캐시 없는 참조 CLI)을 배포 CLI 판정과 나란히 돌립니다. 로그를 끈 두 실행은 상태를 나누지 않습니다(이 머신 약 135초 → 97초). (#505)
- test(plugin-management): 응답하는 가짜 Codex app-server 경우(linger, spawn)의 시간 제한을 2초·3초로 둡니다. 클라이언트의 마감은 초 단위라 제한이 1초이면 실제 여유가 0~1초로 흔들려, 바쁜 macOS 러너에서 `hooks/list` 응답을 놓치고 실패했습니다. 제한까지 기다려야 하는 hang 경우는 1초 그대로입니다. (#504)
- 문서: PickAPlugin 에디터 추천 배지 추가 (#535)

## v3.11.6 - 2026-11-17

- fix(bash): 인터프리터 heredoc 본문의 런타임 전역 이름을 `.env*` 파일로 읽던 오탐을 고칩니다. 명령에 `<<`가 있으면 런타임 전역 예외(`process.env.X` 등)를 통째로 건너뛰었기 때문에, `node <<'EOF'`나 `python3 - <<EOF` 본문의 `process.env.ROUTE`가 `*.env.*`에 걸렸습니다. (#487)
  - 동작 변경: `<<`가 있는 명령은 줄 단위로 읽고, 그 줄에 인터프리터 하나만 있는 heredoc(`node <<'EOF'`, `python3 - <<EOF`, `bun run -`, `deno run -`)의 본문에서만 런타임 전역 이름을 경로로 읽지 않습니다. 문자열 리터럴 안의 이름, 이름과 `/`가 같은 줄에 있는 경우, 문자열이 닫히지 않은 줄, 따옴표 없는 구분자 본문의 `$(`·백틱, 다른 형태의 heredoc, 본문 밖의 이름, 같은 이름의 실제 파일이 있는 경우는 지금처럼 막습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(bash): 작은따옴표로 감싼 프로그램 단어 안의 정규식 글을 셸 glob으로 읽던 오탐을 고칩니다. `python3 -c`, `node -e`, jq 필터, awk 프로그램 안의 `id[_a-z]*`, `id_*`, `/id_r?a/`가 shell-expanded 검사에서 `id_rsa`로 펼쳐질 수 있는 glob으로 읽혔습니다. (#487)
  - 동작 변경: 프로그램 단어 전체의 `[ ] * ?`를 shell-expanded 검사용 사본에서만 글자로 읽습니다. literal 검사는 원문을 그대로 읽습니다. 조건이 있습니다. python·node는 같은 줄 앞에 파이프가 없어야 하고, awk는 `getline`·`ARGV`·명령 파이프가 없어야 합니다. 어느 프로그램이든 `open`, `File`이 든 이름(`FileIO`, `GzipFile`, `readFileSync` 등), `readdir`, `Glob`을 쓰지 않아야 하고, 출력은 `wc`·`head`·`sort`·`grep` 같은 텍스트 필터로만 가야 합니다. `cat ~/.ssh/id[_r]*`, `jq . ~/.ssh/id[_r]*`, `awk 1 id[_r]*`처럼 프로그램 밖의 glob 피연산자는 그대로 막습니다. 알려진 한계 두 가지가 있습니다. jq 필터에서 `(` 바로 뒤에 필드 접근이 오는 형태(`select(.name | test("id[_a-z]*"))`)는 아직 막힙니다(#491). `polars.read_csv("d/id_[a-z]*")`처럼 패턴 인자를 스스로 펼치는 서드파티 reader는 이 예외로 통과합니다(#492).
  - 사용자가 할 일: 없습니다. #491의 형태가 막히면 `.["name"]`이나 `(.name)`으로 쓰면 됩니다.
  - 운영자가 할 일: 없습니다.
- ci(native): Native redactor contracts 시간 제한을 25분으로 올린다 (#490)

## v3.11.5 - 2026-11-17

- perf(bash): 진단 로그를 끈 상태(`AGENT_GUARD_LOG_MODE=off`)의 Bash PreToolUse가 보호 경로 검사에서 deny 목록 항목마다 grep을 따로 띄우지 않습니다. 합친 정규식 파일은 상태 디렉터리에만 두었기 때문에, 상태 디렉터리가 없는 off 모드에서는 한 번도 쓰이지 않았습니다. 그래서 `printf 'build passed'` 같은 깨끗한 명령 하나에 항목 60개 × 검사 4번 = grep 240번과 정규식 생성용 서브셸 약 1,000개가 들었고, nightly 성능 측정의 `pre-bash-clean`(homebrew, off)이 v3.7.0 기준 5%를 다시 넘었습니다. (#477, #488)
  - 동작 변경: 상태 디렉터리가 없으면 합친 정규식을 그 호출의 비공개 실행 디렉터리(`mktemp -d`로 만든 mode 700 디렉터리, 종료할 때 함께 지움)에 모드마다 한 번 만들고, 같은 호출의 모든 검사가 그 파일을 씁니다. 판정은 바뀌지 않습니다. 합친 파일은 "어느 항목과도 맞지 않음"일 때만 믿습니다. 맞는 줄이 있거나, grep이 실패하거나, 파일이 항목 수만큼 완성되지 않았거나, 실행 디렉터리가 없거나 심볼릭 링크이거나 쓸 수 없으면 지금처럼 항목별 검사가 판정합니다. 상태 디렉터리를 쓰는 로그 켬 모드의 캐시(이름에 든 식별자, 오래된 파일 정리)는 그대로입니다. 이 머신에서 측정한 결과(40쌍 중앙값, CPU user+sys): 깨끗한 Bash PreToolUse 한 번의 grep이 242번에서 10번, fork가 약 1,090번에서 약 380번으로 줄었고, CPU는 v3.7.0보다 gitleaks 8.30.1로 25~27%, 스텁 스캐너로 43~45% 적습니다(변경 전에는 각각 +1~4%, +4~7%). CI 성능 게이트 통과 여부는 performance workflow에서 확인해야 합니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- feat(doctor): `agent-guard doctor`가 오래된 셸 연동을 알려 줍니다. v3.9.0 전에 `setup-shell`을 실행한 `~/.zshrc`·`~/.bashrc`에는 marker 사이에 resolver 전체(약 155줄)가 그대로 남아 있고, `~/.agent-guard/shell-init.sh`(`--no-command-wrapping`이면 `shell-init-no-wrapping.sh`)는 `setup-shell`을 실행한 시점의 resolver 사본이라 이후 resolver 수정이 반영되지 않는데, 지금까지는 어느 쪽도 알려 주지 않았습니다. (#482)
  - 동작 변경: `setup-shell`이 쓰는 resolver 파일의 첫 줄이 `# agent-guard shell-init bootstrap v1 (managed by agent-guard setup-shell; rerun it to regenerate)` 형식 줄로 바뀝니다. `doctor`는 `~/.zshrc`나 `~/.bashrc`에 v3.9 이전 인라인 블록이 있거나, resolver 파일에 형식 줄이 없거나 더 오래된 형식 줄이 있으면 `shell integration:`으로 시작하는 안내 줄을 출력합니다. 안내만 하므로 종료 코드는 바뀌지 않고, 어떤 파일도 고치지 않습니다. 현재 형태면 아무것도 출력하지 않습니다. SessionStart 출력(모델 context)과 `setup` 출력은 바뀌지 않고, 예전 블록과 파일도 지금처럼 로드됩니다. `--rc`로 고른 rc 파일은 확인하지 않습니다.
  - 사용자가 할 일: `doctor`가 안내하면 안내된 `agent-guard setup-shell` 명령(플러그인 설치는 `/agent-guard:setup-shell`)을 다시 실행합니다. rc 블록은 한 줄로 바뀌고 resolver 파일은 새로 써집니다. 그 뒤 셸과 그 셸에서 띄운 세션을 다시 시작합니다.
  - 운영자가 할 일: 없습니다.
- fix(shell-init): `setup-shell --no-command-wrapping`로 설치한 셸 연동이 아무것도 불러오지 못하던 문제를 고칩니다. `shell-init --no-command-wrapping`이 snippet을 다 출력하고도 종료 코드 1로 끝나서, `~/.agent-guard/shell-init-no-wrapping.sh`가 그 결과를 "불러올 것 없음"으로 읽고 버렸습니다. 그래서 opt-out으로 설치한 셸에는 `agx`도, SessionStart가 확인하는 버전 표시도 없었습니다. (#482)
  - 동작 변경: `shell-init --no-command-wrapping`이 종료 코드 0으로 끝나고, opt-out rc를 불러온 셸에 `agx`와 nudge, 버전 표시가 생깁니다. 명령 wrapper(`cat`·`env` 등 감싸기)는 여전히 만들지 않습니다. 기본 설치(`setup-shell`)가 출력하는 내용은 바뀌지 않습니다.
  - 사용자가 할 일: `--no-command-wrapping`으로 설치했다면 업데이트 뒤 새 셸을 엽니다. rc와 resolver 파일을 다시 쓸 필요는 없습니다.
  - 운영자가 할 일: 없습니다.
- refactor(hooks): 플러그인 hook 명령마다 들어 있던 약 2.2 KB inline resolver와 infrastructure-failure 정책을 플러그인에 함께 실리는 `hooks/launch.sh` 하나로 옮겼습니다. 이제 Claude·Codex hook 명령은 이벤트마다 subcommand만 다른 약 500바이트 한 줄입니다(`sh -c 'r=${PLUGIN_ROOT:-}; [ -n "$r" ] && for q in "$r" "${r%/*}/current" "${r%/*}"/[0-9]*.[0-9]*.[0-9]*; do [ -f "$q/hooks/launch.sh" ] && exec sh "$q/hooks/launch.sh" codex hook-stop "$r"; done; ...'`, Claude는 `CLAUDE_PLUGIN_ROOT`와 `claude`). Claude Code가 차단 이유 앞에 붙여 보여 주던 2 KB 명령(#294)도 이 한 줄로 줄어듭니다. (#482)
  - 동작 변경: host가 고른 완전한 버전 디렉터리 우선, 세션 중 삭제된 디렉터리의 `current`·가장 높은 완전한 semver 형제 복구, 존재하지만 불완전한 디렉터리에 형제를 대신 쓰지 않는 규칙, closed의 매번 이유 출력, open의 세션당 한 번 경고, `AGENT_GUARD_HOOK_HOST` 고정, stdin 전달은 그대로 launcher가 지킵니다. 달라지는 점은 셋뿐입니다. (1) launcher를 어디에서도 찾지 못하면(plugin-root 변수가 없거나 캐시 전체가 사라진 경우) 명령 줄 자체의 fallback이 open 모드에서 세션당 한 번이 아니라 호출마다 경고합니다. closed는 전처럼 매번 이유와 함께 exit 2입니다. (2) 세션 중 디렉터리가 삭제됐을 때 launcher가 없는 이전 버전 형제로는 복구하지 않습니다(다운그레이드와 세션 중 삭제가 겹칠 때만 해당). (3) 경고 marker 디렉터리 기본값이 CLI와 같은 `${TMPDIR:-/tmp}/agent-guard-warnings-$(id -u)`가 되고 umask 077로 만들어집니다. dash처럼 `$UID`가 없는 셸에서는 지금까지 모든 계정이 `agent-guard-warnings-user`를 함께 썼으므로, 업데이트 직후 경고가 한 번 더 보일 수 있습니다.
  - 사용자가 할 일: Codex 사용자는 업데이트 뒤 agent-guard hook을 한 번 다시 신뢰해야 합니다. 검토할 명령은 이제 위의 짧은 launcher 한 줄이며, `agent-guard doctor`가 다시 신뢰가 필요한 상태와 절차를 알려 줍니다. 앞으로 resolver 수정은 `hooks/launch.sh`에만 들어가므로 hook 명령 문구는 바뀌지 않습니다(Codex는 플러그인 내용으로도 신뢰하므로 플러그인 업데이트마다 다시 신뢰하는 것은 그대로입니다). Claude Code 사용자는 할 일이 없습니다.
  - 운영자가 할 일: 없습니다.

## v3.11.4 - 2026-11-17

- fix(bash): 검증 메모를 남기는 Bash 명령의 본문에 `` `@next/env` `` 같은 백틱 글이 있으면, `env`를 실행하는 명령 치환으로 읽는 deny 줄(`deny-bash-patterns.txt` 19번째 줄) 때문에 "blocked risky shell command by deny pattern"으로 막히던 오탐을 고칩니다. 작은따옴표 단어와 따옴표로 감싼 delimiter의 here-document 본문 안에서는 셸이 `` `…` ``·`$(…)`를 치환하지 않습니다. deny 목록 자체는 바꾸지 않았습니다. (94S-1712, #485)
  - 동작 변경: deny 패턴 검사 전에, 셸이 글자 그대로 넘기고 그 글을 데이터로만 다루는 명령이 받는 백틱과 `$(`의 `$`만 `_`로 바꿔 읽습니다(나머지 글자는 그대로 검사합니다). 대상은 두 가지입니다. (1) `<<'EOF'`·`<<"EOF"`·`<<-'EOF'` here-document 본문 중, 보호 경로 검사가 이미 데이터로 인정하는 모양(본문을 쓰기만 하는 `cat`·`tee`, stdin에서 본문을 읽는 `gh pr|issue … --body-file -`·`git commit -F -`)이고, 같은 명령의 다른 구간이 inert 명령 목록(`echo`·`cat`·`grep` 등)이나 `mkdir`·`git`뿐일 때. (2) here-document가 없는 줄의 작은따옴표 단어 중, 줄의 모든 명령이 메시지 값 예외와 같은 inert 목록에 있고 리다이렉션·그룹·서브셸·백그라운드·대입 접두사·`$'…'`·큰따옴표 안 치환이 없을 때. 다시 토큰화해 바뀐 것이 그 글자뿐임을 확인하지 못하면 원문을 그대로 검사합니다. 계속 막히는 것: 큰따옴표 안(`echo "…"`)과 따옴표 없는 delimiter(`<<EOF`) 본문의 백틱, `env`·`printenv`·`` echo `env` ``·`echo $(env)`·`cat .env`, 본문이나 인자를 실행할 수 있는 `sh`·`bash -s`·`sudo sh`·`ssh host`·`python3 -`·`xargs sh -c`가 읽는 here-document, `cat <<'EOF' | sh`, 쓴 파일을 같은 명령에서 다시 실행하는 경우, 앞에서 `cat`을 함수·alias·`PATH`로 바꾸는 경우, `sh -c '…'`·`bash -c`·`eval`·`ssh host '…'`·`xargs`·`trap`·`watch`·`find -exec`·`su -c`·`docker exec`·`git config alias`·`awk`·`perl -e`가 받는 작은따옴표 인자, `echo '…' | sh`, `echo '…' > x.sh`, here-document 뒤 줄의 실제 명령. 분류하지 않아 계속 막히는 모양: `<<\EOF`·`<<E'O'F` delimiter, 한 줄의 here-document 둘, 끝 줄이 없는 본문, here-string `<<<`, 명령 치환 안의 here-document, `printf`처럼 inert 목록에 없는 명령의 인자, here-document와 작은따옴표 인자가 같은 명령에 함께 있는 경우.
  - 사용자가 할 일: 없습니다. 위 모양이 아닌 곳에 백틱 글을 넣어야 하면 `gh … --body-file -`에 `<<'EOF'` here-document로 본문을 넘기세요.
  - 운영자가 할 일: 없습니다.
- fix(scan): `git push --force-with-lease=agent-access-team-only:<커밋 SHA>` 처럼 브랜치 이름에 `access`·`token` 같은 키워드가 든 force-with-lease 기대값의 커밋 SHA를 generic-api-key가 비밀값으로 잡아, Bash PreToolUse 검사가 명령을 막고 UserPromptSubmit 검사가 보고문을 버리던 문제를 고칩니다. (#478)
  - 동작 변경: gitleaks.toml에 generic-api-key만 대상으로 하는 줄 단위 예외를 추가했습니다. 줄이 `--force-with-lease=<ref>:<소문자 hex 40자 또는 64자>` 하나를 갖고, 그 뒤가 공백이나 줄 끝일 때만 면제합니다. `<ref>`는 영문자·숫자·`._/@+-`만 허용합니다. 같은 줄의 나머지에서는 generic-api-key의 구분자 `=`, `:`, `>`, `,`, `|`, `?` 뒤에 공백·따옴표·백틱이 오고, 그 뒤가 토큰 문자(`[\w.=+/-]`) 9자 이하이거나 토큰 문자가 아닌 문자여야 합니다. 그래서 `git add -A && git commit -m "fix(scope): tighten, then check" && git push --force-with-lease=...`처럼 커밋 메시지의 콜론·쉼표 뒤에 짧은 낱말만 오는 한 줄 명령은 이제 통과합니다. 구분자 뒤에 값 길이(10자 이상)의 토큰 문자열이 오면 줄 전체가 면제되지 않아 두 값 모두 계속 막힙니다. 예: `api_token=<hex>`, 메시지 안의 `token: <hex>`, 뒤따르는 `curl -H "X-Api-Key: <hex>"`. 콜론이나 쉼표 바로 뒤에 10자 이상 붙은 낱말(`docs: restructure-readme`)이나 같은 줄의 두 번째 lease가 있으면 계속 막히니, 메시지를 줄이거나 커밋과 푸시를 줄을 나눠 실행해야 합니다. 41자 이상 hex, 대문자 hex, 따옴표로 감싼 값, 값 뒤에 토큰 문자가 붙은 경우, git이 받지 않는 `--force-with-lease <ref>:<sha>` 두 인자 표기, 다른 옵션은 면제하지 않습니다. `access_token: <hex>`, `api_token=<hex>`, `ACCESS_KEY="<hex>"` 같은 키워드 대입과 접두사 없는 `access-token:<hex>`는 계속 막힙니다. 벤더 규칙은 바뀌지 않습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(bash): Bash 명령의 `curl -u 이름:비밀번호`·`--user 이름:비밀번호`를 deny 패턴으로 막고, 따옴표로 감싼 URL scheme(`git clone "https"://…`)과 따옴표·백슬래시로 쪼갠 명령 이름(`c'u'rl`, `"sec"urity`, `s'ecurity'`)도 같은 deny 줄로 막습니다. 셸은 실행 전에 따옴표를 지우므로, 원문 글만 보던 패턴이 놓치던 우회입니다. (#470)
  - 동작 변경: `-u`/`--user` 값에 `:` 뒤 비밀번호가 있으면 막습니다(`-uuser:pw`, `--user=user:pw`, `-su user:pw`, 빈 사용자 `-u :pw`, 따옴표 값, `-u "$U:$P"` 같은 변수 쌍 포함). 이름만 주는 `-u user`(비밀번호를 대화형으로 받음), 빈 비밀번호 `-u user:`·`-u :`, 쌍 전체를 변수 하나로 주는 `-u "$CREDS"`는 통과합니다. deny 패턴은 원문 글에 더해 따옴표를 지운 사본도 검사합니다. 사본에서 따옴표를 지우는 단어는 여러 조각으로 쪼갠 단어와 명령 자리의 따옴표 단어뿐이고, 따옴표 안에 공백·줄바꿈·`;`·`|`·`&`·`(`·`)`·`<`·`>`·백틱이 있으면 그대로 둡니다. 그래서 `grep "printenv" src`, `'a|env|b'`, `echo "load the env"`, JSON 본문처럼 따옴표로 감싼 인자 하나는 이전과 같이 판정합니다. 커밋·PR 메시지 값 예외와 `ORCA_*` 변수 조회 예외는 사본에도 똑같이 적용됩니다. URL 안 비밀번호를 큰따옴표로 감싼 `https://u:"$PW"@host`도 이제 막습니다. 알려진 잔여: `$'\x63url'` 같은 ANSI-C escape, `sh -c`·변수로 명령을 나눈 경우, URL 안에서 `$(<file)`로 읽은 비밀번호, `curl --proxy-user`/`-U`, `wget --user`/`--password`(대문자 `PASSWORD` 글자가 없을 때)는 막지 않습니다. 닫히지 않은 따옴표는 글 끝에서 닫힌 것으로 읽습니다(셸은 그런 명령을 실행하지 않습니다). 따옴표로 쪼갠 단어가 그대로 deny 줄과 맞으면, 그 단어가 `echo` 인자 같은 데이터여도 막힙니다(따옴표 없이 쓴 같은 글이 이미 막히는 것과 같습니다).
  - 사용자가 할 일: curl에 basic 인증이 필요하면 `-u 이름`만 주어 비밀번호를 대화형으로 받거나, `--netrc-file`·`-K` 설정 파일을 쓰세요.
  - 운영자가 할 일: 없습니다.
- fix(bash): keychain을 읽는 `security find-generic-password`·`find-internet-password` deny 줄이 `dump-keychain` 줄과 같은 왼쪽 경계를 씁니다. 그래서 이름이 `security`로 끝나는 다른 명령(`my-security`, `mysecurity`, `my_security`)의 `find-*-password`는 더는 막지 않습니다. (#469)
  - 동작 변경: `security ...`, `/usr/bin/security ...`, 줄 처음이나 `;`·`&&`·`|`·공백 뒤의 `security find-*-password`는 이전과 같이 막습니다. 바로 앞 글자가 영문자·숫자·`_`·`.`·`-`인 경우만 다른 명령 이름의 일부로 보고 통과시킵니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- perf(bash): `printf 'build passed'`처럼 `sed` 글자가 다른 낱말 안에 들어 있을 뿐인 Bash 명령은 더는 jq·sed 필터 예외 경로를 돌지 않습니다. 이 경로의 사전 검사가 `sed`를 낱말 경계 없이 찾아서, `passed`·`used`·`closed`·`released` 같은 낱말이 있는 깨끗한 명령마다 PreToolUse가 awk를 3번 더 실행했고, nightly 성능 측정의 `pre-bash-clean`(homebrew, off)이 v3.7.0 기준 5%를 넘었습니다. (#477)
  - 동작 변경: 사전 검사가 `sed`를 온전한 이름일 때만 인정합니다(같은 함수의 `jq_names_tool`과 같은 규칙). 막는 범위는 줄지 않습니다. 사전 검사는 예외 경로로 들어갈지만 정하므로, 건너뛰면 명령 전체가 그대로 보호 경로 검사를 받습니다. 달라지는 판정은 한 가지로, #463 이후 우연히 통과하던 `j''q -r .key passed.json`(따옴표로 쪼갠 jq 이름과 `sed` 글자가 든 다른 낱말이 함께 있는 명령)이 다시 막힙니다. `sed -n 1p file`처럼 실제 sed 명령과 jq 명령의 예외는 그대로입니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(redact): `client secret: must be rotated monthly`·`- password: should not be logged anywhere`처럼 비밀값 이름 뒤 콜론에 그 값을 어떻게 다루는지 설명하는 영어 문장이 오는 글을 프롬프트 가드가 더는 막지 않고, 출력 마스킹도 그 문장을 가리지 않습니다. 대입문 probe가 콜론 뒤 첫 낱말(`must`)을 비밀값으로 보던 탓입니다. (94S-1705, #481)
  - 동작 변경: 예외는 콜론 형태에서 따옴표·백틱 없이 온 값의 첫 낱말이 `must`·`should`·`shall`·`will`·`would`·`might`·`needs`·`when` 중 하나(소문자만)이고, 그 뒤로 같은 줄 끝까지 영문 소문자로만 된 낱말이 둘 이상 공백 한 칸씩(탭·연속 공백 제외) 이어질 때뿐입니다. 줄 끝의 마침표 하나와 그 뒤 공백만 떼고 판정하므로, 쉼표·세미콜론·마침표 둘 이상 같은 기호, 숫자, 대문자, 한글이 줄 안 어디에든 있으면 값은 계속 막고 가립니다. 뒤따르는 낱말은 하나씩 따로 판정해 비밀값 모양(24자 이상 소문자 연속 등)이면 값 전체를 계속 막고 가립니다. 키를 따옴표로 감싼 JSON 모양이면 예외가 아닙니다. 백틱이나 큰따옴표·작은따옴표 안 문장, `=` 대입, 목록에 없는 낱말로 시작하는 문장(`client secret: rotated monthly`), 대문자로 시작하는 `Must`, 낱말 하나뿐인 값(뒤에 `#` 주석이 붙어도), `passphrase: correct horse battery staple`(따옴표 없이와 백틱 안 모두)은 바뀌지 않습니다. 목록 낱말은 EFF large·short 단어 목록에 없는 것만 골랐지만, 원래 Diceware 목록에는 `must`·`shall`·`will`·`would`·`might`·`when`이 있습니다. 그래서 목록 낱말로 시작하고 소문자 낱말 둘 이상이 이어지는 따옴표 없는 패스프레이즈(예: `passphrase: must have more coffee`)는 이제 막히지도 가려지지도 않습니다. 같은 모양으로 줄 끝까지 가는 YAML 값도 마찬가지입니다. gitleaks 규칙은 바뀌지 않습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.
- fix(bash): `command jq -r '.a.key' s.json`, `/usr/bin/jq -r .a.key s.json`처럼 `command` builtin이나 시스템 경로로 실행한 jq의 필드 선택자(`.a.key`·`.b.p8`·`.c.env`)를 deny-read 경로로 보고 막던 오탐을 고칩니다. 이슈의 `jq -r '.a.key' s.json`, `jq -r '.a.key, .b.p8, .c.env' s.json`은 #462·#464 이후 main에서 이미 통과하며, 이번에 회귀 시험으로 고정합니다. (#468)
  - 동작 변경: jq 필터 예외(필터의 필드 이름만 지우고 다른 단어는 그대로 검사)가 맨 jq뿐 아니라 옵션 없는 `command jq`와 `/usr/bin/jq`·`/bin/jq`·`/usr/local/bin/jq`·`/opt/homebrew/bin/jq`에도 적용됩니다(sed도 같은 위치 규칙). 첫 번째 비옵션 인자만 필터로 보고, `-f`가 있거나 `--arg`·`--rawfile`·`--slurpfile` 값, 그 뒤 파일 피연산자, 리다이렉션은 계속 검사하므로 `jq . .env`, `jq -r .a.key x.key`, `command jq --rawfile v x.key '.a' s.json`은 계속 막힙니다. `command -v jq`, `./jq` 같은 다른 경로의 jq, `xargs jq`, 그리고 `cat s.json && command jq '.a.key' s.json`처럼 첫 파이프라인 뒤 구간의 `command jq`·시스템 경로 jq는 바뀌지 않고 계속 막힙니다(그 위치의 맨 jq는 #464대로 예외를 받습니다).
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.

## v3.11.3 - 2026-11-17

- fix(redact): `client secret: `PUT /v1/login-providers/:id/client-secret`` 처럼 비밀값 이름 뒤 콜론에 HTTP 메서드와 경로가 오는 설명문을 프롬프트 가드가 더는 막지 않고, 출력 마스킹도 그 경로를 가리지 않습니다. 대입문 probe가 백틱 안 값 전체를 비밀값으로 보던 탓입니다. (#479)
  - 동작 변경: 예외는 콜론 형태에서 따옴표 없이 또는 백틱 안에 온 값이 `GET`·`HEAD`·`POST`·`PUT`·`PATCH`·`DELETE`·`OPTIONS` 중 하나와 공백 한 칸(탭 제외), 경로이거나, 메서드 없이 세그먼트 둘 이상인 경로일 때뿐입니다. 경로 문자는 영문자·숫자·`._~:{}-`만 허용하고, 세그먼트마다 따로 판정해 비밀값 모양이거나 10자리 이상 숫자가 있으면 값 전체를 계속 막고 가립니다. `=` 대입, 큰따옴표·작은따옴표 값, 쿼리 문자열, 소문자 메서드, 메서드 없는 한 세그먼트 경로는 바뀌지 않습니다. 5자 이하로 쪼갠 짧은 세그먼트들은 비밀값 모양 검사(6자 미만 제외)에 걸리지 않으므로, 그런 모양의 낮은 엔트로피 값은 이 자리에서 막히지 않습니다. gitleaks 규칙은 바뀌지 않습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.

## v3.11.2 - 2026-11-15

- fix(redact): 이름이 Secret으로 끝나는 함수나 필드 뒤에 콜론과 이슈 트래커 id가 오는 글(`- setClientSecret: ABC-123 조건을 따른다`)을 프롬프트 가드가 더는 막지 않고, 출력 마스킹도 그 id를 가리지 않습니다. 대입문 probe가 콜론 뒤 4자 넘는 값을 모두 비밀값으로 보던 탓입니다. (#471)
  - 동작 변경: 예외는 세 조건을 모두 갖춘 경우뿐입니다. 키는 `Secret` 바로 앞 글자가 소문자나 숫자인 이름입니다(`clientSecret`, `setClientSecret`; `jwtSecret`·`webhookSecret` 같은 설정 키도 해당). 값은 콜론 뒤에 따옴표 없이 또는 백틱 안에 온 대문자 이슈 id입니다. 같은 줄에서 값 뒤에 영문자나 한글 음절로 시작하는 낱말이 이어져야 합니다. 그래서 줄 끝, 쉼표 뒤 다음 키(YAML flow mapping), `#`·`//`·`;` 주석, 숫자나 기호(줄표 같은 비ASCII 기호 포함)로 시작하는 꼬리는 예외가 아닙니다. 이슈 id의 팀 키는 영문 대문자·숫자 10자 이하이고, 대문자가 하나 이상 있어야 합니다(숫자로 시작해도 됨). `-` 뒤 숫자는 0으로 시작하지 않는 6자리 이하입니다. 끝의 한국어 조사 하나(백틱 안에서는 쉼표도)는 떼고 판정합니다. `secret:`·`api_secret:`·`CLIENT_SECRET:`와 password·token·key 키, 줄 끝에서 끝나는 YAML 값, `=` 대입, JSON 문자열, 소문자나 대소문자가 섞인 값, 더 긴 숫자는 계속 막고 가립니다. gitleaks 규칙은 바뀌지 않으므로, 엔트로피가 높은 id는 gitleaks가 여전히 잡을 수 있습니다. 반대로 위 세 조건을 갖춘 자리에서는, 사람이 고른 엔트로피 낮은 `대문자 단어-숫자` 모양 값(예: 계절 이름과 연도)이 이슈 id와 모양으로 구별되지 않아 이제 막히지도 가려지지도 않습니다.
  - 사용자가 할 일: 없습니다.
  - 운영자가 할 일: 없습니다.

## v3.11.1 - 2026-11-15

v3.11.0은 릴리스 머지 뒤 main이 움직여 태그를 발행하지 못했고, 같은 내용이 이 버전에 포함된다.

- ci: native platform 워크플로를 실제로 실행하는 테스트 변경에만 PR에서 기동 (#474)
- ci: 릴리스 시 직렬 전체 테스트를 main CI 성공 확인으로 대체 (#473)
- release: v3.11.0 (#472)
- fix(mcp): Figma MCP 도구의 fileKey·file_key 파일 키를 비밀값으로 보지 않는다 (#466)
- fix(hooks): 훅마다 statusMessage 이름을 붙여 Codex /hooks의 Unnamed hook을 없앤다 (#465)
- fix(bash): grep 앞 구간 판정이 믿는 위치의 jq·sed에도 필터 예외를 적용한다 (#464)
- fix(bash): sed s 명령의 정규식을 보호 경로 검사에서 뺀다 (#463)
- feat(redact): deny-read mask 모드에서 루트 dotenv 값을 출력에서 마스킹한다 (#460)
- feat(hooks): Claude PostToolUseFailure의 실패 출력에서 secret을 찾아 마스킹되지 않았음을 알린다 (#461)
- fix(bash): jq 필터의 env 멤버 이름을 보호 경로 검사에서 뺀다 (#462)

## v3.11.0 - 2026-11-15

- fix(mcp): Figma MCP 도구의 fileKey·file_key 파일 키를 비밀값으로 보지 않는다 (#466)
- fix(hooks): 훅마다 statusMessage 이름을 붙여 Codex /hooks의 Unnamed hook을 없앤다 (#465)
- fix(bash): grep 앞 구간 판정이 믿는 위치의 jq·sed에도 필터 예외를 적용한다 (#464)
- fix(bash): sed s 명령의 정규식을 보호 경로 검사에서 뺀다 (#463)
- feat(redact): deny-read mask 모드에서 루트 dotenv 값을 출력에서 마스킹한다 (#460)
- feat(hooks): Claude PostToolUseFailure의 실패 출력에서 secret을 찾아 마스킹되지 않았음을 알린다 (#461)
- fix(bash): jq 필터의 env 멤버 이름을 보호 경로 검사에서 뺀다 (#462)

## Unreleased

- feat(hooks): Claude Code에서 도구 호출이 실패하면 `PostToolUse` 대신 `PostToolUseFailure`가 실행됩니다. Claude 플러그인 manifest와 `examples/claude/settings.project.json`이 이 event를 `PostToolUse`와 같은 matcher·20초 timeout으로 등록하고, 새 subcommand `hook-post-tool-failure`가 실패 출력(`error`)을 성공 출력 마스킹과 같은 detector로 검사합니다. (#444, #461)
  - 동작 변경: host가 이 event에 `additionalContext`만 허용하므로 실패 출력은 마스킹되지 않고 그대로 모델에 갑니다(`updatedToolOutput`, `decision: "block"`, exit 2 모두 error 글을 바꾸지 못합니다. host 쪽 요청: anthropics/claude-code#97278). secret 모양 값을 찾으면 값은 적지 않고 종류만 밝혀, 마스킹되지 않았다는 것과 그 값을 되풀이하거나 쓰지 말고 사용자에게 교체가 필요할 수 있다고 알리라는 내용을 `additionalContext`로 보냅니다. `logs export`에는 `hook-post-tool-failure` 기록이 outcome `warned`로 남습니다. 깨끗하면 아무것도 출력하지 않습니다. 검사를 못 하면 깨끗하다고 하지 않고 `AGENT_GUARD_INFRA_FAILURE_MODE=open`에서는 세션마다 한 번, `closed`에서는 매번 알립니다. 막을 수 있는 것이 없으므로 두 모드 모두 exit 0입니다. JSON 객체가 아니거나 `error`가 없는 입력은 그대로 통과합니다. `AGENT_GUARD_OUTPUT_REDACT=off`면 검사하지 않습니다. Codex manifest는 바뀌지 않습니다.
  - 사용자가 할 일: Claude Code 플러그인을 갱신하고 플러그인을 다시 읽습니다. 경고가 나오면 그 자격 증명을 교체합니다.
  - 운영자가 할 일: standalone 설정을 쓰면 `examples/claude/settings.project.json`의 `PostToolUseFailure` 항목을 settings에 더합니다.
- feat(redact): `AGENT_GUARD_DENY_READ_MODE=mask`이면 출력 마스킹이 프로젝트 루트 dotenv 파일의 값을 알려진 값으로 보고, 출력에서 그 값과 정확히 같은 부분을 모두 `[REDACTED]`로 바꿉니다. 키 이름이 일반적이고 공급자 접두사도 없는 secret(`APP_SEED=...`, 또는 같은 값이 로그 줄·argv 목록·URL 비밀번호에 그대로 나온 경우)이 그동안 마스킹을 지나가던 #98의 잔여를 줄입니다. Claude·Codex `PostToolUse`와 `agent-guard exec`/`agx`에 똑같이 적용됩니다. (#445, #460)
  - 동작 변경: 기본값 `block` 모드에서는 바뀌지 않습니다. 출력 마스킹을 위해 dotenv 파일을 열지 않으며 잔여도 그대로입니다. `mask` 모드에서는 이벤트 `cwd`(`exec`는 작업 디렉터리)와 그 Git 최상위 디렉터리 바로 아래 파일 중, 이름이 deny-read 목록에 있고 mask-file이 dotenv로 읽는 파일만 씁니다. 하위 디렉터리, symlink, `.env.example` 같은 템플릿, `.envrc`는 읽지 않습니다. 8바이트보다 짧은 값, 불리언, 숫자, 빈 값, 그리고 영문자·숫자·기타 문자 중 두 종류 이상을 섞지 않은 값(`development`·`localhost` 같은 평범한 단어)은 쓰지 않습니다. 따라서 영문자로만 된 긴 secret은 잡지 않습니다. 정확히 같은 문자열만 바꾸며 인코딩한 변형은 잡지 않습니다. 읽을 수 없거나 dotenv 부분집합 밖인 파일은 값을 내지 않고(`${VAR}` 참조·백틱·여러 줄 값이 한 줄이라도 있으면 그 파일 전체가 해당), 다른 규칙의 마스킹은 그대로 진행합니다. 값은 한 번의 실행 동안 메모리에만 두며 감사 로그·캐시·경고·오류 메시지에 쓰지 않습니다. 필터를 통과한 값은 secret으로 쓰이지 않은 곳(예: `db.example.com` 같은 호스트 이름)에서도 출력 어디서나 마스킹됩니다.
  - 사용자가 할 일: 없습니다. `mask` 모드에서 끄려면 `AGENT_GUARD_KNOWN_VALUE_REDACT=off`를 설정합니다. `AGENT_GUARD_OUTPUT_REDACT=off`도 이 기능을 끕니다. 루트 dotenv 파일 밖에 있는 secret은 여전히 잡지 않습니다.
  - 운영자가 할 일: 없습니다.
- fix(hooks): hook마다 `statusMessage` 이름을 붙여, Codex `/hooks` 화면에서 agent-guard hook 5개가 "Unnamed hook"이 아니라 `agent-guard: checking tool call`처럼 보입니다. Claude manifest의 hook 6개(`PostToolUseFailure` 포함)에도 같은 이름을 붙였고, Claude와 Codex 모두 hook이 도는 동안 이 글을 상태 표시로 보여 줍니다. - fix(hooks): hook마다 `statusMessage` 이름을 붙여, Codex `/hooks` 화면에서 agent-guard hook 5개가 "Unnamed hook"이 아니라 `agent-guard: checking tool call`처럼 보입니다. Claude manifest의 hook 6개(`PostToolUseFailure` 포함)에도 같은 이름을 붙였고, Claude와 Codex 모두 hook이 도는 동안 이 글을 상태 표시로 보여 줍니다. hook 명령·matcher·timeout은 바뀌지 않습니다. (#465)
  - 동작 변경: hook이 도는 동안 보이는 상태 글만 바뀝니다. 막기·스캔 결과와 종료 코드는 같습니다.
  - 사용자가 할 일: Codex는 hook 항목과 플러그인 내용으로 trust를 검사합니다. 그래서 hook을 직접 trust해 둔 설치는 이 버전으로 갱신하면 agent-guard hook이 모두 `modified`가 되고, 다시 trust할 때까지 실행되지 않습니다. 관리형(managed) trust로 받는 설치는 그 설정을 따릅니다. 갱신 뒤 `agent-guard doctor`를 실행하고, 안내대로 TUI의 "Hooks need review"에서 다시 trust합니다. Claude는 할 일이 없습니다. `examples/`의 hook 설정을 복사해 쓰는 독립 설치는 이름이 필요할 때 `statusMessage`를 직접 더합니다.
  - 운영자가 할 일: 없습니다.

## v3.10.0 - 2026-11-15

### 주요 변경

- feat(doctor): Codex가 `PATH`에 있으면 `agent-guard doctor`가 Codex에 agent-guard hook trust를 묻습니다. 잠깐 띄운 `codex app-server`의 `hooks/list`를 쓰므로 모델은 부르지 않습니다. Codex는 hook 항목과 플러그인 내용으로 trust를 검사하므로, `hooks.json`이 그대로여도 플러그인을 갱신하면 agent-guard hook이 모두 `modified`가 되어 실행되지 않을 수 있습니다. 이 상태를 이제 알립니다. (#458)
  - 동작 변경: agent-guard hook이 `modified`·`untrusted`(검토 필요)이거나 꺼져 있으면 `doctor`가 exit 1로 끝나고, TUI의 "Hooks need review"에서 다시 trust하는 절차를 출력합니다. 응답을 읽지 못하면 ok가 아니라 unverified로 보고하고, 이때 종료 코드는 바꾸지 않습니다. Codex용 `plugin status`·`plugin install`·`plugin update`(이미 일치하는 경우 포함)도 같은 결과를 출력하지만 종료 코드는 바꾸지 않습니다. ok는 새 Codex 프로세스가 읽는 설정의 스냅샷이며, hook 실행을 관찰한 것은 아닙니다. agent-guard는 trust를 직접 쓰지 않습니다.
  - 사용자가 할 일: 플러그인을 갱신한 뒤 `agent-guard doctor`를 실행하고, 안내가 나오면 그 절차대로 다시 trust합니다. 확인을 끄려면 `AGENT_GUARD_CODEX_TRUST_CHECK=off`를 설정합니다. 이 확인은 Codex app server를 띄우므로, 여느 Codex 시작처럼 네트워크에 접속하거나 Codex 자체 캐시를 갱신할 수 있습니다.
  - 운영자가 할 일: 없습니다. v3.9.0 노트의 "Codex hook trust를 다시 받을 필요가 없습니다"는 틀렸습니다. 플러그인 내용이 바뀌면 Codex hook을 다시 trust해야 합니다.

## v3.9.0 - 2026-11-14

### 주요 변경

- feat(shell): `setup-shell`이 shell rc에 약 155줄 블록 대신 시작·끝 마커와 한 줄 `[ ! -r ~/.agent-guard/shell-init.sh ] || . ~/.agent-guard/shell-init.sh`만 씁니다. 실행 전에 캐시 바이너리를 검증하는 resolver는 그 파일로 옮겼고 내용은 같습니다. 두 파일 모두 캐시의 `current` 링크와 캐시 기준 경로만 적으므로, 플러그인 버전이 바뀌어도 다시 쓸 필요가 없습니다. 마스킹·deny·hook 동작과 hook manifest는 바뀌지 않습니다. (#455, #456)
  - 동작 변경: `setup-shell`을 다시 실행하면 예전 블록을 같은 자리에서 새 블록으로 바꿉니다(블록 뒤의 rc 줄 순서가 유지됩니다). `--no-command-wrapping`은 `~/.agent-guard/shell-init-no-wrapping.sh`를 따로 씁니다. 파일이 없으면 rc 줄은 아무것도 하지 않고 종료 상태 0으로 끝나므로, `set -e`로 rc를 읽는 스크립트도 멈추지 않습니다. 이때 SessionStart가 "can no longer load" 안내를 보이며, 이 안내는 이제 부모 셸에서 물려받은 `AGENT_GUARD_SHELL_INIT_VERSION`이 있어도 나옵니다. 같은 계정에서 다른 설치 경로로 `setup-shell`을 실행하면 마지막 실행이 그 파일을 씁니다.
  - 사용자가 할 일: 새 블록을 원하면 `/agent-guard:setup-shell`(독립 설치는 `agent-guard setup-shell`)을 한 번 다시 실행하고 셸과 세션을 다시 시작합니다. 예전 블록도 그대로 동작합니다. 독립 설치를 지울 때는 rc 블록과 함께 `~/.agent-guard/shell-init*.sh`도 지웁니다.
  - 운영자가 할 일: 없습니다. hook manifest가 바뀌지 않으므로 Codex hook trust를 다시 받을 필요가 없습니다.
- fix(scan): 접두사가 있는 UUID 모양 key(LaunchDarkly 서버 SDK key 모양, `sdk-`와 소문자 UUID)를 shape 규칙 `agent-guard-vendor-token-shape`로 잡습니다. `sdk-` 뒤에 패키지 이름 같은 일반 단어가 오면 잡지 않습니다. (#453)
- chore(platform): Intel Mac(x86_64-apple-darwin) 지원을 끝냅니다. 마지막 지원 버전은 v3.8.2입니다. 이후 릴리스는 `agent-guard-redact-x86_64-apple-darwin` helper(archive의 `libexec/`와 별도 asset)를 배포하지 않습니다. `native-validation.json`의 targets는 3개입니다. CI는 macOS Intel 러너를 쓰지 않습니다. (#450)
  - 동작 변경: Intel Mac에서는 CLI가 native helper를 고르지 않고 셸/jq 치환기를 씁니다. hook이 막히지는 않습니다. v3.8.2에서 남은 Intel helper가 있어도 실행하지 않으며, 독립 설치 스크립트가 업데이트 때 지웁니다. 독립 설치 스크립트와 Homebrew formula(caveats)는 Intel Mac에서 설치·업데이트 때 지원 종료 안내를 보입니다.
  - 사용자가 할 일: Apple silicon Mac과 Linux는 할 일이 없습니다. Intel Mac에서 검증된 native helper를 계속 쓰려면 v3.8.2에 머무릅니다. 독립 설치는 설치 스크립트를 `AGENT_GUARD_VERSION=3.8.2`로 실행하고, 그 뒤 `agent-guard update`를 하지 않습니다. Homebrew는 v3.8.2에서 `brew pin agent-guard`를 씁니다. `AGENT_GUARD_RUST_CORE_BIN`이나 `AGENT_GUARD_EXPERIMENTAL_OUTPUT_PREPARE_BIN`에 Intel helper 경로를 직접 넣었다면, 업데이트 뒤 그 파일이 없어 jq 단계로 돌아가므로 설정을 지웁니다.
  - 운영자가 할 일: 다음 릴리스의 Phase 2는 main push native run의 세 플랫폼 artifact만 읽습니다. `public-native-release.yml`은 targets가 3개인 릴리스만 통과시키므로 v3.8.2 이하를 다시 검증하는 데 쓰지 않습니다.
- fix(hooks): Bash 명령의 `security dump-keychain`(옵션 유무와 관계없이)과, URL userinfo에 비밀번호가 든 명령(`scheme://user:password@host`, 사용자 이름이 비거나 비밀번호가 셸 변수여도)을 deny 패턴으로 막습니다. 비밀번호 없는 `ssh://git@host`, scp형 `git@host:repo`, URL path·query 안의 `@`, 한 단어로 붙은 JSON 안에서 URL 뒤에 오는 메일 주소, 커밋 메시지 값 안의 메일 주소와 URL은 이 패턴으로 막지 않습니다. 알려진 잔여: `postgres://postgres:postgres@localhost`처럼 로컬 기본 자격 증명 URL, 명령 글 안의 자리표시 URL, 비밀번호 변수 이름만 쓰는 대입·`export`·heredoc 줄, `https://[^:]+:[^@]+@` 같은 grep 정규식 글, 태그와 digest를 함께 쓴 컨테이너 transport 참조(`docker://alpine:3.19@sha256:…`), 큰따옴표 없이 URL 뒤에 `@`가 오는 한 단어 payload(`url=http://localhost:3000&email=a@b`)도 막힙니다. URL 안에서 비밀번호를 큰따옴표로 감싸거나 `$(<file)`로 읽으면(`https://u:"$PW"@host`) 막지 않습니다. (#449)
- fix(scan): `clientId`·`tokenRef`·`credential_ref`·`token_id`처럼 이름 끝이 `Id`·`Ref`·`_id`·`_ref`인 칸에 소문자 UUID 하나만 있으면 `generic-api-key` finding으로 보지 않습니다. Edit/Write 검사, 커밋 검사, `scan-path`, 출력 마스킹에 똑같이 적용됩니다. 접미사 앞 이름이 대소문자와 관계없이 `secret`이나 `secrets`로 끝나면(`secretId`, `secretRef`, `secret_ref`, `clientSecretRef`, `secret_id`) 이전과 같이 잡습니다. Vault AppRole과 Consul/Nomad의 secret id가 UUID이기 때문입니다. `SecretID`·`SECRET_ID`·`secret-id`, 대문자 UUID, 같은 줄의 다른 secret, 공급자 전용 UUID 규칙(Heroku, Snyk, HubSpot)도 그대로 잡습니다. 따옴표 UUID 뒤에 글자가 이어져 셸에서 더 긴 값이 되면 새 규칙 `agent-guard-reference-id-concatenation`이 잡습니다. 다만 secret이 아닌 참조 id의 셸 대입에서 따옴표 UUID 바로 뒤에 `,` `]` `}` 한 글자만 붙고 값이 끝나면, Python 여러 줄 키워드 인자와 구별할 수 없어 잡지 않습니다. (#448)

### 그 밖의 변경

- fix(tests): mktemp가 실패하면 cleanup trap 전에 시험 스크립트를 끝낸다 (#454)
- ci(perf): nightly 성능 실패 issue에 러너 CPU를 적고 latency만 오른 확정 행을 노이즈 의심으로 표시한다 (#451)
- ci(perf): 성능 측정을 main push에서 빼고 nightly·릴리스 PR에서 돌리며 nightly 실패는 issue로 알린다 (#447)
- ci(perf): 9쌍에서 넘은 케이스만 21쌍으로 확인해 러너 노이즈 실패를 줄이고 실패한 성능 job을 드러낸다 (#446)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#441)
- perf(scan): 동일 바이트의 clean 판정을 캐시해 반복 gitleaks 실행을 줄인다 (#443)
- fix(hooks): orca orchestration ask의 --question 값을 메시지 값으로 본다 (#442) — v3.16.3에서 제거 (#725)
- perf(hooks): 훅 한 번마다 띄우던 jq·mktemp·보조 프로세스를 줄인다 (#440)
- fix(hooks): 변수 이름과 참조만 담은 소스 출력을 실행 후 마스킹에서 뺀다 (#439)
- fix(hooks): gh·git commit이 stdin으로 읽는 heredoc 메시지 본문을 보호 경로 매치에서 뺀다 (#438)
- fix(hooks): 메시지 값의 명령 치환을 구조적으로 판정하고 quoted heredoc 본문만 문자열로 본다 (#437)
- fix(hooks): 따옴표 안의 python 첨자를 env.* glob 오탐으로 막지 않는다 (#436)
- ci(lint): ShellCheck를 파일당 1프로세스로 실행해 메모리 피크를 낮춘다 (#435)
- fix(hooks): 차단 사유 코드를 감사 기록에 남겨 codex exec에서도 원인을 찾게 한다 (#434)
- fix(tests): audit-log 시험이 호출 위치의 Git 작업 트리에 영향받지 않게 한다 (#433)
- fix(scan): 실제 gitleaks가 없는 샤드에서 auto-wake 대조 시험을 건너뛴다 (#431) — 이 allowlist는 v3.16.2에서 제거 (#721)
- fix(scan): auto-wake 인박스 key의 dispatch id를 generic-api-key 오탐에서 뺀다 (#428) — v3.16.2에서 제거 (#721)
- chore: 생성물·실험·계획 문서와 측정 원본을 삭제하고 재발을 막는다 (#430)
- perf(hooks): 보호 경로 정규식 컴파일 결과를 캐시해 Bash 훅 CPU를 줄인다 (#429)
- bench: 공개 7버전 실측 비교와 한국어 HTML·정확도 보고서 (#425)
- fix(hooks): 숫자만 든 브래킷이 ASCII 글자 자리를 대신하지 못하게 한다 (#422)
- fix(hooks): 소스 코드의 타입 주석과 멤버 참조를 출력 마스킹에서 뺀다 (#421)
- fix(hooks): 런타임 환경 객체 멤버 접근과 jq 보간을 보호 경로 텍스트 매치에서 뺀다 (#418)
- fix(hooks): ORCA_·CLAUDE_JOB_DIR 변수 조회를 환경 덤프 차단에서 뺀다 (#419) — ORCA_ 부분은 v3.16.2에서 제거 (#720)

## v3.8.2 - 2026-11-06

- fix(hooks): heredoc 본문과 산문 placeholder를 오탐으로 막지 않는다 (#423)
- ci: PR의 Fused contracts에서 macOS Intel 잡을 뺀다 (#417)
- fix(hooks): 마스킹된 토큰 값을 secret-like 할당으로 오인하지 않는다 (#416)
- ci: bump actions/upload-artifact from 4.6.2 to 7.0.2 (#401)
- ci: bump actions/setup-go from 6.5.0 to 7.0.0 (#400)
- ci: bump actions/download-artifact from 4.3.0 to 8.0.2 (#399)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#402)
- ci: 성능 비교를 차단 조건에서 빼고 중복 잡을 줄인다 (#415)

## v3.8.1 - 2026-11-06

- fix(hooks): 메시지 본문 오탐을 줄이고 set·$(env) 환경 출력 구멍을 막는다 (#405)
- ci: PR macOS matrix를 줄이고 전체 검증 체크를 구분한다 (#408)

## v3.8.0 - 2026-11-05

### 선택형 출력 처리 통합

- 기존 core에 JSON 문자열 추출·framing을 위한 `prepare-v1`을 추가하고, private 중간 파일과 출력 처리를 통합하는 선택형 경로를 제공합니다. 전체 재작성은 아니며 탐지·scanner·정책·PII·호스트 계약은 기존 셸에 남습니다. 기본 출력 파이프라인은 바꾸지 않습니다.
- `AGENT_GUARD_EXPERIMENTAL_OUTPUT_PIPELINE=fused`와 검증된 절대 `AGENT_GUARD_EXPERIMENTAL_OUTPUT_PREPARE_BIN`을 함께 선택합니다. 소스만 있는 Git marketplace 플러그인은 기존 `AGENT_GUARD_RUST_CORE_BIN`도 같은 바이너리로 지정해 준비·치환에 공유합니다. 두 번째 helper나 Rust 컴파일러 설치는 필요하지 않습니다. helper 실패·누락은 원래 jq 단계로, 모듈 누락은 원래 파이프라인으로 복귀합니다. 선택 설정을 지우고 호스트를 재시작하면 기본 경로로 돌아갑니다.
- Claude/Codex의 기존 설치·업데이트 명령을 유지합니다. Git marketplace 설치는 같은 릴리스의 독립 사전 빌드 core를 연결할 수 있으며 호스트 캐시를 수정할 필요가 없습니다. 신뢰하는 실행 파일 재정의 계약과 체크섬 검증 방법은 [설치 안내](https://github.com/JeongJaeSoon/agent-guard/blob/v3.8.0/docs/installation.ko.md)를 참고하세요.

### 기본 경로의 수정

- 일반 문자열 출력의 framing에서 이스케이프가 없는 구간을 한 번에 처리해 긴 값의 반복 복사 비용을 줄입니다. 이스케이프가 있는 구간은 기존 상태 처리를 유지하며 제어 문자·비 UTF-8 바이트·문맥 경계·최장 일치의 독립 기대값을 검사합니다. 마스킹 범위와 scanner는 바꾸지 않습니다.
- 호스트가 절대 경로의 일반 실행 파일을 호출할 때 셸 내장 경로 처리를 사용해 시작 시 자식 프로세스 두 개를 줄입니다. 상대 경로·심볼릭 링크 체인의 기존 해석과 실제 설치 루트 선택은 유지합니다.
- 문자열 없는 상한 초과 숫자/불리언 JSON의 보수적 복귀에서 항등 변환과 큰 인자 복사를 줄입니다. 해당 ASCII 구간에만 C locale을 적용한 뒤 이전 값과 set/unset 상태를 복원합니다. 기존 327680-byte 상한, 구조·숫자 치환 기대값, 20초 조건을 유지합니다.
- 버전 확인 자식이 이미 종료됐는데 부모 처리가 지연되면 watchdog이 늦게 timeout으로 바꾸던 경합을 수정합니다. 이미 회수된 자식과 아직 회수되지 않은 zombie 상태를 구분하며, 상태 조회 실패 때는 보수적인 timeout 처리를 유지합니다. 정상 종료·실패 종료·실제 지연 자식의 전후 검사를 포함합니다. 실제로 실행 중인 scanner의 2초 제한과 open/closed 정책은 바꾸지 않습니다.
- 최초 v3.7.0 Intel 출력 불일치의 자료가 없으므로 동일 원인으로 소급 확정하지 않습니다. 후속 실제 CI에서 scanner 준비 timeout을 관측했지만, 위 경합이 모든 간헐 지연의 원인이라고 주장하지 않습니다. 공개 기준본의 진단 실패도 원시 자료에 남깁니다.

### 성능 근거와 한계

사전 실험 head `9fb3c1d`는 실제 공개 v3.7.0을 기준으로 같은 scanner·입력·설정, 실제 2CPU/1GiB/swap0에서 시작 비용 포함 9쌍 교대 측정을 수행했습니다. 두 호스트·audit 세 상태·scanner 세 종류의 378개 비교에서 독립 출력 불일치와 일반 경로 지연·CPU 5% 초과 회귀는 0이었습니다.

- stdlib 비교 빌드의 다중 문자열 목표: 지연 15.34~16.78%, CPU 13.92~15.08% 감소.
- 실제 Homebrew scanner의 같은 목표: 지연 14.07~17.05%, CPU 12.48~15.38% 감소.
- 공식 scanner의 같은 목표: 지연 2.93~5.82%, CPU 3.88~6.19% 감소. 모든 설치나 작업에 10% 개선을 주장하지 않습니다.
- Claude/Homebrew 부하 검사에서 동시 4요청 처리량은 6.02→7.34 req/s, CPU는 2.652→2.261초/8요청이었지만, 표본 RSS 합은 214.35→236.98MiB로 증가했습니다. 최대 자식 RSS와 공유 페이지를 중복 집계할 수 있는 표본 RSS 합은 구분합니다. 메모리 절감은 입증하지 않았습니다.

위 원인별 실험은 공개 redactor를 양쪽에 유지하고 prepare helper를 분리한 구성입니다. 실제 설치의 공유 core 구성도 공식/Homebrew와 audit 세 상태에서 별도로 측정하며, 독립 출력·일반 경로 회귀·Homebrew 목표 개선을 배포 관문으로 검사합니다. 숫자 fallback의 단일 진단 시간을 평균 성능으로 사용하지 않습니다. 설치 비용과 반복 사용의 손익, 실패한 후보 및 최종 설치 구성의 원시는 [상세 보고서](https://github.com/JeongJaeSoon/agent-guard/blob/b0fac5c79ccd8666bbe237182f19f1b0aae6b060/bench/results/fused-output/README.ko.md)에서 구분합니다.

호환성을 깨야 할 필요성은 확인하지 못했습니다. v4.0.0을 위한 불필요한 계약 변경을 만들지 않고 선택형 기능을 v3.x에 추가합니다. 공식 scanner의 의존성 실험을 전체 설치에 적용하면 Homebrew에서 회귀하므로 scanner 일괄 교체는 계속 기각합니다.

## v3.7.1 - 2026-11-04

### 출력 복구와 진단

- jq 1.8.1처럼 깊은 JSON을 정상 종료 상태로 불완전하게 출력하는 경우, 손상된 중간 응답 대신 보존된 원본 PostToolUse 이벤트에서 복구합니다. 독립 parser가 성공하면 중첩 배열 구조를 유지하며 호스트 응답을 한 번만 출력합니다. 원본도 복구할 수 없을 때의 비밀값 없는 실패 응답은 유지합니다.
- scanner 준비 실패 경고에 `Scanner readiness: timeout.` 같은 고정 원인 코드를 추가합니다. 입력·파일 경로·scanner 원문은 포함하지 않으며 기존 시간 제한, open/closed 정책, 세션별 경고 제한을 유지합니다. timeout 코드는 실패 단계를 나타내며 간헐적 준비 지연의 근본 원인이 해결됐다는 의미는 아닙니다.
- CLI·설정·탐지·마스킹·호스트 계약과 기존 Claude/Codex 설치 방식을 유지합니다. 일반 사용자에게 Rust 또는 Go 컴파일러 설치를 요구하지 않습니다. 공개 자산의 체크섬 검증, 네 플랫폼 바이너리 선택, 셸 경로 복귀와 기존 정상 설치 보존은 v3.7.0의 계약을 유지합니다.

### 성능 실험의 범위

공식 gitleaks의 초기화 비용을 줄이는 의존성 후보를 별도 빌드하여 실제 공개 v3.7.0과 비교했습니다. 제한 자원에서 큰 개선을 확인했지만 Homebrew의 기존 backend에는 회귀가 있어 전체 설치 교체를 기각했습니다. 이 후보는 이 릴리스의 기본 scanner에 포함하지 않습니다. 실험 개선율을 v3.7.1의 사용자 성능 개선으로 해석하지 마세요. 기존 Rust 준비 후보도 목표 10% 개선에 못 미쳐 채택하지 않았습니다.

- [실험·기각 근거와 미해결 항목](https://github.com/JeongJaeSoon/agent-guard/blob/v3.7.1/bench/scanner/README.ko.md)
- [실패를 포함한 원시 측정과 체크섬](https://github.com/JeongJaeSoon/agent-guard/tree/v3.7.1/bench/results/scanner-startup)
- [검증 안내](https://github.com/JeongJaeSoon/agent-guard/blob/v3.7.1/docs/verification.ko.md)

호환성을 깨야 할 필요성은 입증되지 않았으므로 v4.0.0 전환을 추가하지 않았습니다.

## v3.7.0 - 2026-11-04

기존 CLI·설정·출력·종료 코드·마스킹 정책과 호스트 계약을 유지하면서, 검증된 문자열 치환 코어를 사전 빌드 Rust 바이너리로 제공합니다. 일반 사용자는 Rust를 설치할 필요가 없습니다. 탐지·PII·정책·호스트 어댑터는 셸에 남으며 전체 Rust 재작성이 아닙니다.

### 배포와 복구

- Linux/macOS × x64/arm64 바이너리와 SHA-256을 공개 자산 및 기존 universal archive에 포함합니다. Linux는 정적 musl이며 glibc 의존성이 없습니다. macOS 배포 대상은 14 이상이고 실제 검증 환경은 두 아키텍처 모두 macOS 15입니다. 그 밖의 OS·커널 실행까지 입증한 것으로 일반화하지 않습니다.
- 배포 아카이브와 Homebrew에서는 해당 플랫폼 바이너리의 체크섬을 확인하고 기본으로 사용합니다. 부재·손상·체크섬 불일치·실행 오류·빈/부분/복수 JSON 출력은 원래 셸/jq 경로로 복귀합니다. `AGENT_GUARD_EXPERIMENTAL_REDACTOR=shell`은 명시적 셸 선택으로 유지합니다.
- Git marketplace 플러그인과 소스 아카이브는 바이너리가 없으므로 셸을 사용합니다. 기존 `AGENT_GUARD_RUST_CORE_BIN`으로 검증된 독립 설치의 바이너리를 지정할 수 있으며 Rust 컴파일이나 호스트 캐시 수정은 필요하지 않습니다.
- 업데이트를 기존 설치 옆에서 준비하고 검증한 뒤 같은 파일시스템에서 교체합니다. 추출·커밋·공개 링크 실패 및 INT/TERM에 대해 기존 정상 설치를 복구합니다. SIGKILL·전원 손실 때의 남은 `previous` 디렉터리 복구는 설치 안내를 따릅니다.
- 릴리스는 최종 PR head와 병합 커밋의 필수 검사 및 네 플랫폼 실제 실행·설치·성능 검증을 요구합니다. 다른 SHA의 바이너리를 발행하거나 기존 공개 자산을 덮어쓰지 않습니다.
- jq 1.6의 입력 끝 NUL 제거 때문에 `exec -- printenv`가 빈 값과 정상 값을 과도 마스킹하던 문제를 고쳤습니다. 인자 경계와 실패 시 전체 마스킹은 유지합니다.

### 측정과 범위

기본 전환 전 Linux x64의 실제 2 CPU·1 GiB·swap 없음 제한에서, 같은 입력·gitleaks 8.30.1·설정으로 시작 비용과 배포 체크섬 검증까지 포함해 측정했습니다. Claude 목표 경로 지연 22.20%·CPU 20.68%, Codex 지연 21.96%·CPU 21.06%가 개선됐고 일반 경로 지연 5% 초과 회귀는 없었습니다. 동시 작업 4개 처리량은 1.562→2.059 요청/초입니다. 이는 해당 입력·환경의 결과이며 다른 플랫폼의 성능이나 메모리 절감 입증이 아닙니다.

- [지원 조건·선택·실패 복귀](https://github.com/JeongJaeSoon/agent-guard/blob/v3.7.0/docs/native-redactor.md)
- [실측 검증 기록과 재현 방법](https://github.com/JeongJaeSoon/agent-guard/blob/v3.7.0/docs/rust-packaged-validation.ko.md)
- [새 측정 원본](https://github.com/JeongJaeSoon/agent-guard/tree/v3.7.0/bench/results/rust-packaged/qualification-30d7df8)

현재 병목만으로 호환성을 깨야 할 필요성은 입증되지 않았습니다. 영역별 후속 후보와 판단 근거를 문서화했고, 버전 번호를 위한 v4 변경은 추가하지 않았습니다.

## v3.6.15 - 2026-11-04

### 변경 사항

- **draft snapshot token 과잉 마스킹 수정**: 문서 도구의 draft 조회 결과에 들어 있는 `d<n>:` 형식의 snapshot token 을 더 이상 가리지 않고, 이 토큰을 인용한 프롬프트도 차단하지 않습니다. 다음 update 요청에 이 토큰을 그대로 보낼 수 있습니다. 면제 조건은 정확한 `snapshotToken`/`snapshot_token` 키와 해당 값 형식이 함께 맞는 경우뿐입니다. 다른 secret 키 아래의 같은 값, env 형식, 그 밖의 값 형식은 계속 가립니다. (#387)
- **Rust 배포 후보 CI**: 네 플랫폼에서 Rust 바이너리를 빌드하고 실제로 실행해 확인하는 CI 를 추가했습니다. 일반 설치 경로는 바뀌지 않습니다. (#388)
- **문서 정리**: 중복 검토 문서를 통합하고, 사용자·개발·측정 자료를 다시 구성했습니다. v3.6.14 발행과 설치 검증 근거를 반영했습니다. (#382)

## v3.6.14 - 2026-11-04

기본 셸 실행의 병목과 도구 호환성을 개선하고, 측정으로 효과를 확인한 Rust 문자열 치환기를 선택형 실험으로 추가했습니다. 일반 설치에 Rust 의존성이 추가되지 않으며 기본 마스킹 정책은 유지합니다.

### 변경 사항

- **셸 성능·프로세스 정리**: 중복 jq 처리와 불필요한 문자열 분할을 줄이고 watchdog 종료 시 남는 프로세스를 정리했습니다. (#377)
- **jq 1.6 과도 마스킹 수정**: NUL이 없는 정상 문자열까지 마스킹되던 판정을 수정했습니다. 실제 NUL이 포함된 값은 계속 보호합니다. (#379)
- **구형 awk 로그 보존 수정**: 반복 정규식을 지원하지 않는 awk에서도 기존 감사 로그 보존 정책이 적용됩니다. (#378)
- **shell 스크립트 인자 판정**: 단일 문자열 변수로 넘긴 스크립트 경로를 리터럴 경로와 동일하게 처리해 안전한 반복 실행의 오탐을 줄였습니다. `-c` 값은 코드로 검사하고 불명확한 값은 기존 closed 정책으로 차단합니다. (#385)
- **선택형 Rust 치환기**: 문자열 치환 단계만 Rust로 실행할 수 있습니다. 바이너리가 없거나 실행이 실패하면 기존 jq 경로로 복귀하고 부분 출력은 폐기합니다. 탐지기·정책·호스트 어댑터는 유지합니다. (#380)
- **개발 도구 Rust 이관**: Python 검증·측정·보고서 스크립트 10개를 Rust 명령으로 옮기고 Python 실행 의존성을 제거했습니다. 기존 입력·기대값·통계 동등성을 유지하며 Python 없는 Docker와 Linux/macOS 계약 검사를 추가했습니다. (#386)
- **측정·시각화**: 반복 측정 원시 데이터, 재현 명령, 한국어 그래프 HTML 보고서를 추가했습니다. (#381)
- **CI**: 같은 PR의 이전 실행만 취소하고 main·수동·릴리스 검증은 보존합니다. jq/awk·Rust 계약 검사를 관련 main 변경에도 실행합니다. HOL scanner를 v1.2.806으로 갱신했습니다. (#383, #364)

### 측정 결과와 적용 범위

최적화된 셸과 Rust를 같은 Docker 환경에서 비교한 결과입니다. 전체 CLI 실행 시간을 측정했으며 Rust 코어만의 속도와 구분했습니다.

| 측정 항목 | 최적화된 셸 | 선택형 Rust | 변화 |
| --- | ---: | ---: | ---: |
| Claude 다수 문자열 치환 지연 | 1,194.1 ms | 868.2 ms | 27.3% 감소 |
| 같은 경로 CPU 시간 | 1,236.4 ms | 910.8 ms | 26.3% 감소 |
| 동시 작업 4개 처리량 | 2.20 요청/초 | 3.08 요청/초 | 40.3% 증가 |
| 동시 작업 4개 표본 RSS 합 | 271.9 MiB | 281.9 MiB | 3.7% 증가 |

메모리 절감은 입증되지 않았습니다. Docker의 컨테이너별 CPU·메모리 제한은 해당 환경에서 적용되지 않았으며 양쪽은 동일한 상위 자원 한도를 공유했습니다. RSS 합은 표본 측정으로 공유 페이지 중복과 순간 최대치 누락 가능성이 있습니다. 이 수치를 모든 입력·운영체제나 전체 Rust 재작성의 효과로 일반화하지 않습니다.

### 호환성·검증

- 차등 검사 1,024건, jq 1.7.1/1.6 각각 호스트·복귀 검사 90건, 기존/Rust 출력 회귀 각각 1,018건, 단위 검사 201건을 통과했습니다.
- 기본 실행은 셸/jq입니다. 일반 사용자는 Rust를 설치할 필요가 없습니다. Rust 실험을 직접 빌드하는 개발자에게만 빌드 도구가 필요하며, 이 릴리스는 플랫폼별 Rust 바이너리를 배포하지 않습니다.
- 실험 활성화·복귀 동작: [native-redactor.md](https://github.com/JeongJaeSoon/agent-guard/blob/v3.6.14/docs/native-redactor.md)
- 그래프 HTML: [rust-performance.ko.html](https://github.com/JeongJaeSoon/agent-guard/blob/v3.6.14/docs/rust-performance.ko.html) (다운로드 후 브라우저에서 열기)
- [원시 측정값·검증 근거](https://github.com/JeongJaeSoon/agent-guard/tree/v3.6.14/bench/results/rust-experiment)

## v3.6.13 - 2026-11-03

- fix(scan): bare key 필드의 레코드 UUID를 generic-api-key 오탐에서 제외 (#375)

## v3.6.12 - 2026-11-02

- fix(hooks): grep/rg 검색 패턴과 새 openssl 출력 경로를 보호 경로 검사에서 제외 (#373)
- fix(hooks): jq filter field names no longer trip the protected-path check (#372)
- docs: 영어 정본을 유지하고 한국어·일본어 안내 추가 (#369)
- docs: 직접 계약 테스트 목록과 Makefile 도움말 정합성 정리 (#362)

## v3.6.11 - 2026-10-30

- fix(hooks): resolve commit and push in compound Bash commands (#367)

## v3.6.10 - 2026-10-30

- fix(prompt-guard): make blocked injected messages recoverable (#365)

## v3.6.9 - 2026-10-28

- perf(masking): streamline framing and reuse redaction plans (#360)
- perf(ci): parallelize navigation by host contract (#361)
- perf(hooks): reuse the gitleaks readiness verdict across hook processes (#359)

## v3.6.8 - 2026-10-27

- fix(hooks): stop reading inert here-documents and plain-word git arguments as unknown code (#357)
- Merge pull request #340 from JeongJaeSoon/codex/status-label-test-layers
- Merge remote-tracking branch 'origin/main' into codex/local-chain-integration-20261024
- Merge pull request #339 from JeongJaeSoon/codex/test-coverage-boundary
- Merge branch 'codex/local-339-integration-20261024' into codex/local-chain-integration-20261024
- test: revalidate selected locations after detector updates
- test: revalidate selected locations after detector updates
- Merge commit '0fb9d6cc2a017d57751aebe728ecf7ba72e832dd' into codex/local-chain-integration-20261024
- Merge remote-tracking branch 'origin/main' into codex/local-chain-integration-20261024
- Merge branch 'codex/test-coverage-boundary' into codex/status-label-test-layers
- docs: date the recorded coverage observation
- test: reject decision fields in fail-open prompt notices
- Merge branch 'codex/exec-raw-probe-failure' into codex/test-coverage-boundary
- Merge branch 'codex/test-coverage-boundary' into codex/status-label-test-layers
- test: assert failure diagnostics do not expose fixture secrets
- test: move status-label variants to direct classification contracts
- test: document layers and guard exec framing failures

## v3.6.7 - 2026-10-23

- fix(hooks): stop over-masking booleans, page cursors and short multibyte words (#353)
- ci: suite job の timeout を 25 分に上げる (#355)
- fix(hooks): resolve command variables in any locale, after closed parens and before builtin-named arguments (#354)

## v3.6.6 - 2026-10-23

- fix(hooks): resolve a literal command variable in the git gate (#351)
- fix(hooks): treat a bracket as a non-boundary before a spanning star (#350)
- fix: Claude の PreToolUse hook が timeout・crash したら tool 呼び出しをブロックする (#349)
- fix: inspect quoted substitutions and honor GIT_DIR in the git gate (#346)
- Merge pull request #337 from JeongJaeSoon/codex/exec-raw-probe-failure
- Merge pull request #336 from JeongJaeSoon/codex/prompt-assignment-failure-policy
- Merge branch 'codex/prompt-assignment-failure-policy' into codex/exec-raw-probe-failure
- Merge remote-tracking branch 'origin/main' into codex/prompt-assignment-failure-policy
- fix: fail closed on exec raw probe errors
- test: name synthetic assignment fixture explicitly
- fix: preserve prompt assignment probe failures

## v3.6.5 - 2026-10-22

- fix: only treat unquoted names as assignments in the git gate (#345)
- fix: follow an unquoted tilde cd target to HOME in the git gate (#344)
- fix: require a pinned letter for one-character star stand-ins in Bash path text (#343)
- test: add direct probe eligibility contracts (#335)
- perf: avoid per-character subshells in deny-path regex construction (#334)
- test: consolidate duplicated function extraction setup (#333)
- test: cover framing producer byte and failure contracts (#332)
- docs: document test layers and scoped source coverage (#329)
- test: add fast version and shell quoting contracts (#331)
- Merge pull request #327 from JeongJaeSoon/codex/ci-runtime-balance
- ci: preserve OS temporary root for permission regression fixtures
- docs: clarify preserved regression assertions and matrix check
- ci: run isolated test partitions on bounded worker bundles
- Merge remote-tracking branch 'origin/main' into codex/ci-runtime-balance
- ci: balance output coverage against latest baseline
- ci: balance test work and name suites by coverage

## v3.6.4 - 2026-10-17

- ci: bump hashgraph-online/ai-plugin-scanner-action (#312)
- fix(hooks): explain every closed block from the manifest resolver (#325)

## v3.6.3 - 2026-10-16

- ci: remove unused scanner setup and simplify validation output (#320)
- fix(pii): keep UTF-8 text out of byte-window regex matching (#322)
- fix(detection): allow source-module mentions in static prose (#321)
- fix(hooks): closed モードの遮断で毎回理由を返し、case の subject をコマンド扱いしない (#318)
- perf(redaction): avoid quadratic assembly of complete framed leaves (#323)

## v3.6.2 - 2026-10-15

- fix(detection): stop the cwd re-parse from recursing on blankless words (#316)
- fix(detection): keep env source modules readable after one static cwd change (#313)

## v3.6.1 - 2026-10-12

- MCP token 키의 `v:<n>` 버전 핸들을 불필요하게 마스킹하지 않도록 수정했습니다 (#309).
- 릴리스 발행 후 Homebrew tap 갱신 PR을 자동 생성하며, 같은 formula와 열린 PR은 재사용합니다 (#310).
- HOL 플러그인 스캐너 Action을 업데이트했습니다 (#302).

## v3.6.0 - 2026-10-11

- feat(hooks): show values the mask allow list names in the masked view (#307)
- feat(hooks): mask deny-value rule matches in the masked view (#306)
- feat(hooks): return a masked view in the block reason of a protected read (#305)
- feat(cli): add mask-file, a masked view of json, yaml, ini and dotenv files (#304)
- docs: add a sponsor line to the README (#301)

## Unreleased

- feat(hooks): in `AGENT_GUARD_DENY_READ_MODE=mask`, values whose key path matches a rule in `~/.config/agent-guard/mask-allow-keys.txt` are shown; the file must sit outside the work tree and the working directory and be private to the user, no variable can supply rules, deny-value rules and the secret scanner still win, and any refused rule or failed check keeps every value masked with a warning
- feat(hooks): in `AGENT_GUARD_DENY_READ_MODE=mask`, deny-value rules from `~/.config/agent-guard/mask-deny-values.txt` and the file `AGENT_GUARD_MASK_DENY_VALUES` names, together, replace every match with `[MASKED]`, comments included; a refused or unreadable rule, a match in a key, or a rule that runs out of time blocks with no view
- feat(hooks): `AGENT_GUARD_DENY_READ_MODE=mask` keeps blocking reads of protected files and puts a masked view of the file in the block reason for a `Read` or a plain `cat PATH`; the view is rescanned, capped at 6,144 bytes, and any failure blocks with no view
- fix(hooks): a `~/` path no longer normalizes to `$HOME/~/...`
- feat(cli): add `mask-file`, which prints a json, yaml, ini or dotenv file with its values replaced by `[MASKED]` and fails closed on anything else; `.envrc` and `*.envrc` are not supported because a shell, not a dotenv reader, reads them

## v3.5.6 - 2026-10-04

- fix(hooks): give Claude Code the block reason as JSON and stop echoing blocked prompts (#299)

## v3.5.5 - 2026-10-04

- chore: match the Action branding color to the new icon (#296)
- docs: record the demo GIF inside Claude Code (#295)
- chore(plugin): match the Codex brand color to the new icon (#293)
- docs: add the Agent Guard icon and a centered README header (#292)
- docs: re-record the demo GIF against the current CLI (#291)
- chore: add GitHub Sponsors funding link (#290)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#289)
- refactor: clean up stale comments, dead branches and drifted docs (#288)

## v3.5.4 - 2026-09-27

- fix(hooks): scan the git commit or push a git alias expands to (#286)
- test: move the shell cd tests from shard 3 to shard 4 (#285)

## v3.5.3 - 2026-09-25

- fix(hooks): check shell -c, eval and split words that hide a git commit (#283)

## v3.5.2 - 2026-09-25

- fix(hooks): scan the repository a shell cd moves git commit and push into (#276)

## v3.5.1 - 2026-09-25

- fix(hooks): decode ANSI-C quoted words before the Bash path check (#279)
- fix(hooks): let one star span several characters of a deny-read entry (#278)
- ci(test): shard tests/run.sh across a five-way CI matrix (#277)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#274)
- fix(hooks): scan changes git commit -a and pathspecs stage themselves (#275)
- docs(readme): highlight commit and push secret blocking (#273)

## v3.5.0 - 2026-09-21

- docs: remove maintainer-only documents and keep user-facing docs in English (#271)
- docs(boundaries): record function hooks (Claude Mods) compatibility probe (#270)
- fix(scan): bound git diff stderr capture at the source (#269)
- feat(scan): add AGENT_GUARD_SCAN_INPUT_MAX_BYTES and bound git diff stderr (#268)
- fix(plugin): make plugin update legible and report release staleness (#267)

## v3.4.5 - 2026-09-20

- fix: classify git diff scan-limit truncation as a size limit, not a git failure (#263)

## v3.4.4 - 2026-09-17

- fix(release): require reviewed two-phase publishing (#257)

## v3.4.3 - 2026-09-17

- ci: HOL plugin scanner action을 v1.2.678로 업데이트 (#250)
- fix: untracked 입력 상한의 SIGPIPE 오분류 수정 (#255)
- docs: 출력 마스킹 범위와 host 가정 명시 (#254)
- fix: expand Claude post-tool matchers (#253)
- fix: make gitleaks resolution deterministic (#252)
- fix: close post-tool masking fail-open paths (#251)
- fix(verification): Tie the live post-tool probe to an audit run ID and make the verification procedure self-contained (#244)

## v3.4.2 - 2026-09-14

- fix(redaction): keep content-block discriminators and pass image/PDF blocks through the output guard (#239)
- docs: support Homebrew 6 release checks (#237)

## v3.4.1 - 2026-09-11

- fix: preserve exact documentation placeholders (#235)
- Separate public and internal rollout documentation (#234)
- Add safe support log file export (#233)
- Add CLI-managed Claude and Codex plugin lifecycle (#232)

## v3.4.0 - 2026-09-11

- Prepare safe internal rollout, support logs, and portable installs (#230)

## v3.3.0 - 2026-09-10

- `PostToolUse` now scans the file a write tool just targeted, so a secret written to a gitignored path, outside the repository, into a *different* repository, or into a `skip-worktree` / `assume-unchanged` file is caught. Those were blind spots before: the working-tree backstop skips all of them (#221, #228).
- `scan-working-tree`, and therefore `/agent-guard:verify`, now covers the index as well as the worktree, both diffed against `HEAD`. Staging a secret and then restoring the file on disk no longer hides it. Content that only differs from the index — a committed secret whose staged removal is undone on disk — is still not reported, because only lines added relative to `HEAD` count (#225).
- Tier-2 PII detection (credit card, US SSN, Korean resident registration number) now requires digit boundaries and a valid Luhn checksum. Epoch-nanosecond timestamps, snowflake-style ids and other long digit runs are no longer read as card numbers, and IPv4 masking rejects out-of-range octets. `AGENT_GUARD_PII_HOOK_MODE=mask` hard-blocks Tier-2 on tool input, so this is what makes that mode usable (#217).
- New `AGENT_GUARD_PII_SKIP` turns individual **Tier-1** types (`EMAIL`, `PHONE`, `IP_ADDRESS`) off — useful when IPv4 masking hides what you are debugging. A skipped type stops being PII entirely, so `block` mode also stops blocking it; the switch is not output-only. Tier-2 names and unknown names are refused with exit 2, and it requires the built-in `regex` provider (#219).
- A Bash path block now names the `deny-read-paths` entry that matched and suggests a non-path-shaped rewrite, instead of only reporting `reason=bash_protected_path_text_match`. The gate still fails closed and no verdict changed; the matched command excerpt is deliberately not echoed, so an authenticated URL in the command cannot reach the transcript through the diagnostic (#220).
- Documentation now matches the code: `/agent-guard:verify`'s scan scope, why gitignored paths are excluded from it, how to distribute policy environment variables through managed settings and verify the value actually took effect, and what Codex managed configuration does and does not offer (#218, #222).

Existing installations need no new setup step: update the plugin and restart the session. In Codex, re-trust the hooks in **Settings > Hooks** after the update, as with any plugin change. `AGENT_GUARD_PII_HOOK_MODE` remains `off` by default; see the README before enabling it, since Tier-2 hard-blocks tool input and a small residual false-positive class remains.

## v3.2.0 - 2026-09-06

- Add an experimental, explicitly enabled pleno-anonymize PII provider with strict response validation. Remote processing remains off by default.
- Preserve standalone executable links during updates, including legacy payload directory aliases.
- Prefer the selected healthy shell cache and reject incomplete or redirected cache payloads. Existing shell integrations should rerun setup-shell after updating.
- Report unavailable direct scans with exit code 3 while preserving fail-closed execution behavior.
- Explain ambiguous Bash protected-path matches without weakening protection. Inline source expressions can still match the conservative path gate.
- Limit the setup skill to explicit invocation and clarify what host dispatch, policy denial, dependency failures, and unobserved execution can establish.
- Clean up GitHub Action scanner downloads after success, failure, and interruption.
- Reject malformed or multiple remote PII response objects and avoid echoing endpoint details in provider failures.

Use the README for installation, optional PII configuration, shell integration, and troubleshooting.

## v3.1.1 - 2026-09-04

- feat: harden multi-host installation and release flow
- fix(detection): exempt the Grep content pattern from the deny-path gate (#188)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#189)
- docs: document strict Bash path matching (#185)
- fix(redaction): mask quoted line-start assignments (#184)

## v3.1.0 - 2026-08-31

- fix: address post-merge hook regressions (#182)
- fix(redaction): accept a carriage return as an assignment delimiter (#181)
- fix(redaction): mask a KEY=value assignment inside a quoted string leaf (#179)
- fix(redaction): close the status-label display leak (#177)
- ci: remove the codex-review workflow (#176)
- feat(hooks): UserPromptSubmit prompt guard — block pasted secrets on both hosts (#173)
- feat(detection): block package-manager credential leak vectors (#172)
- fix(redaction): gate display masking on the value shape (#171)
- fix(detection): allow env source modules with an intermediate segment (#170)
- fix(setup-shell): support a fish login shell in setup and detection (#155)
- ci: bump openai/codex-action from 1.11 to 1.12 (#174)
- ci: bump hashgraph-online/ai-plugin-scanner-action from 1.2.514 to 1.2.533 (#175)
- fix(redaction): enforce short-value probe eligibility (#163)
- fix(pii): validate regex and experimental http adapters (#154)
- fix(hooks): prefix the Claude setup-skill invocation with a slash (#151)
- feat(shell)!: remove 1.x bang-guard compat flags; fail loud on unknown args (#167)
- refactor(hooks): render hook manifests from one template; dedup inline helpers (#166)
- chore(ci): cap job runtime on merge-gating workflows (#165)
- refactor(hosts): keep host-specific surfaces in sync with generic logic (#164)
- Merge pull request #161 from JeongJaeSoon/codex/env-template-filename-policy
- fix(detection): detect path-qualified cwd wrappers
- fix(detection): guard reevaluated template paths
- Merge remote-tracking branch 'origin/main' into codex/env-template-filename-policy
- Merge pull request #162 from JeongJaeSoon/codex/submission-artifact-lifecycle
- docs(submission): repin shell re-evaluation guard
- fix(detection): keep re-evaluated tokens guarded
- docs(submission): repin env template fix
- fix(detection): reject dynamic env template tokens
- fix(submission): require reviewed remote inputs
- chore(submission): repin merged env template payload
- Merge remote-tracking branch 'origin/main' into codex/env-template-filename-policy
- chore(submission): repin hardened env template payload
- fix(detection): preserve env template deny boundaries
- refactor(submission): render catalog pin after merge
- Merge pull request #153 from JeongJaeSoon/fix/display-redaction-chained-colon-labels
- chore(submission): repin env template payload
- fix(detection): handle env template filenames safely
- chore(submission): re-pin reviewed plugin payload
- Merge remote-tracking branch 'origin/main' into fix/display-redaction-chained-colon-labels
- Merge pull request #160 from JeongJaeSoon/codex/p1-invalid-toml-escape
- chore(submission): re-pin reviewed plugin payload
- fix(lockfiles): handle TOML escape boundaries
- chore(submission): re-pin reviewed plugin payload
- fix(lockfiles): reject invalid TOML escapes
- Merge pull request #157 from JeongJaeSoon/codex/p2-escaped-quote-redaction
- chore(submission): re-pin reviewed plugin payload
- test(exec): cover trailing printenv values
- fix(redaction): bound trailing printenv values
- test(exec): clarify large fixture indirection
- chore(submission): re-pin reviewed plugin payload
- test(exec): cover repeated large printenv values
- fix(redaction): bound printenv output modeling
- test(exec): keep high-cardinality probe single-shot
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): fail closed on printenv metadata
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): preserve bounded exec masking
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): guarantee whole-output fallback
- chore(submission): re-pin reviewed plugin payload
- perf(redaction): preflight oversized output
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): bound gitleaks output scanning
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): fail closed on raw temp errors
- chore(submission): re-pin reviewed plugin payload
- perf(redaction): fast-path framed assignment probes
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): fail closed across bounded output paths
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): bound all detector records
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): stream large hook output into jq
- chore(submission): re-pin reviewed plugin payload
- fix(redaction): bound high-cardinality output work
- Merge origin/main into codex/p2-escaped-quote-redaction
- Merge pull request #159 from JeongJaeSoon/codex/p1-lockfile-same-line-secrets
- chore(submission): re-pin reviewed plugin payload
- fix(detection): reject incomplete TOML state
- chore(submission): re-pin reviewed plugin payload
- fix(detection): reject malformed checksum tails
- chore(submission): re-pin reviewed plugin payload
- fix(detection): reject incomplete TOML filtering
- chore(submission): re-pin reviewed plugin payload
- fix(detection): preserve binary lockfile bytes
- Merge remote-tracking branch 'origin/main' into codex/p1-lockfile-same-line-secrets
- ci: bump hashgraph-online/ai-plugin-scanner-action (#147)
- ci: bump actions/checkout from 7.0.0 to 7.0.1 (#146)
- chore(ci): re-pin marketplace .source.sha and verify linter download checksums (#152)
- fix(detection): validate package-lock snapshots
- fix(detection): scope structural lockfile hashes
- test: assemble shared redaction fixture safely
- fix(detection): scan context-free lockfile fragments
- fix: redact short punctuated secrets safely
- fix: preserve byte-exact output redaction
- test: clarify printenv fixture indirection
- fix: preserve exact exec redaction output
- fix: redact multiline secrets per output leaf
- fix(detection): parse structural lockfile fields
- test(redact): construct secret fixtures at runtime
- fix(detection): scan beside lockfile checksums
- fix(redact): mask through escaped quotes
- fix(redact): mask secrets behind non-status colon labels
- fix(detection): narrow lockfile checksums and output redaction (#145)
- fix(runtime): keep Agent Guard stable across plugin upgrades (#143)
- fix(security): scan-accuracy + shell-parsing hardening batch (#125-#134)
- Add a host-neutral setup-shell workflow for Codex (#144)

## v3.0.1 - 2026-07-22

- fix: handle sandboxed Agent Guard setup (#141)
- docs: surface the setup skill as a Claude Code entry point (#135)
- fix(hooks): report a scan that could not run distinctly from a detection (#137)
- fix(security): close verified scan bypasses + finish v3.0.0 release (#124)

## Unreleased

- fix(hooks): treat malformed `UserPromptSubmit` JSON as an infrastructure
  failure instead of collapsing a failed `jq` extraction into an empty prompt.
  The opt-in closed policy now blocks; the default open policy emits one
  host-shaped degradation notice.
- fix(shell): when SessionStart still receives a fish `$SHELL`, require both
  `.bashrc` and `.zshrc` managed blocks to remain loadable. The host snapshot may
  choose either shell, so one surviving rc can no longer silence the warning
  while the other snapshot path is unprotected.
- fix(redaction): limit the `:` equals-assignment delimiter to the quoted string
  leaf it was added for. Serialized output such as
  `{"log":"API_KEY=<value>"}` still masks, while valid compact source such as
  the JavaScript labelled statement `label:API_KEY=config.apiKey;` is preserved
  on display and accepted by the prompt guard.
- fix(redaction): accept a carriage return as an assignment delimiter. A `\r`
  before the key hid the assignment completely, on display and at the prompt
  guard, so a secret printed after a progress meter, a spinner, or on
  classic-Mac line endings reached the model in full and was not blocked when
  pasted back:

  ```
    0 12.3M    0 16384    0     0  50000      0\rAPI_KEY=<secret>   ->  no rewrite
  ```

  `\r` is a delimiter for the same reason it is edge whitespace on the value
  side: it separates fields on screen and belongs to neither. It joins the
  leading class of both assignment forms and of the status-label test, so the
  prose chain the status allowlist protects (`error: password: authentication
  is disabled`) is now recognised after a carriage return too — previously the
  label went unseen there and the prose was masked. Measured against the
  previous release commit over 2,518 carriage-return shapes: 357 real leaks
  closed, 6 false-positive prose masks removed, and every other newly masked
  case byte-identical to what that commit already produced with a space in the
  same position. The status guard in `scan_line` tests the delimiter character
  directly and had to agree: with the carriage return between the label and the
  key (`error:\rpassword: <prose>`) the colon assignment matches at the CR, and
  while that check accepted only space and tab the label went unrecognised and
  the prose was masked.
- fix(redaction): mask a `KEY=value` assignment inside a quoted string leaf
  (#178). The ordinary shape of a tool that returns a serialized log —
  `{"log":"starting with API_KEY=<value>"}` — reached the model in full on the
  heuristic path. Two causes, both needed. The enclosing string's own closing
  quote rode along on the value token, and `looks_like_reference()` tests for an
  embedded quote without position, so a terminator at the very end marked the
  token a nested reference and skipped it; a single trailing quote is now
  stripped the way trailing `}`/`]`/`)` already were, and only when the
  assignment does not itself begin with a quote, so the line-start re-scan of a
  value an outer quoted assignment already claimed cannot emit a narrower
  mapping that beats it. And `:` was not accepted as the delimiter before a
  quoted key, so the JSON form never matched at all — it joins the class away
  from `[`, since `[:` opens a POSIX character class and invalidates the whole
  regex. Credential-handling source code is unchanged: `os.environ["DB_PASSWORD"]`
  and `ENV.fetch("SESSION_KEY")` keep interior quotes and stay references.
  Display redaction and the prompt guard; the block/detect path is unchanged.
  The strip stops at the redaction sentinel: `password=[REDACTED]"` would
  otherwise lose the `]` that belongs to the marker, so `[REDACTED` was
  re-emitted as a secret and a stray `]` appended — compounding on every pass
  and making the prompt guard block text Agent Guard had itself redacted.
  A trailing carriage return is skipped as edge whitespace, so CRLF output —
  Windows tools, PowerShell, Docker and CI logs — masks the same shape it
  does on LF; the carriage return itself is preserved.
- fix(redaction): close the status-label display-redaction leak (#156). The
  seven-word status allowlist (`error`, `warning`, `info`, `note`, `debug`,
  `fatal`, `hint`) let a secret that gitleaks does not recognise reach the model
  unmasked whenever it sat behind one of those labels — `error: password:
  <value>` and `warning: db_password: <value>` were displayed in full. The label
  cannot settle it, because it is identical in the prose chain the allowlist
  exists to protect (`error: password: authentication is disabled`), so the
  VALUE now decides: a token whose shape reads as a credential (a digit beside a
  letter, an uppercase run starting past the first character, or a single-case
  alphabetic run longer than any ordinary word) masks, while a word, path,
  number, clock time or date stays visible. The chained shape
  (`response: error: api_key: <value>`) is covered by the same gate. Display
  redaction only; the block/detect path is unchanged. An unterminated quoted
  value (truncated output) is captured and classified when the leaf ends rather
  than skipped, so a credential-shaped one still masks. A captured value is recorded in
  both its literal and its edge-trimmed form, so a bare recurrence of a
  credential that was padded or split across a newline behind its label
  masks as well. Residual: an
  all-lowercase alphabetic secret shorter than 24 characters is indistinguishable
  from a prose word on this path and stays visible.
- docs: record why the deny-read Bash gate is NOT narrowed (#99). `echo
  foo.key`, `echo see also foo.pem` and `jq -r .key data.json` are reported as
  `blocked shell command referencing a deny-listed path` although nothing is
  read and no such file exists. A command-position narrowing that dropped word
  operands of commands which take no file operands was written, measured and
  removed again: every revision of it let a real read through. A newline or `&`
  starts another command, `|` hands the dropped word to `xargs cat`, a path- or
  quote-qualified name resolves to a different program than the one compared, an
  external binary resolves through PATH at execution time so a wrapper inherits
  the exception, and an exported Bash function named `echo` or `printf` beats
  the builtin — so even a builtin name does not identify what will run. A text
  gate that cannot name the program cannot safely drop its operands. #99 stays
  open as an accepted false positive; the counter-examples are pinned as tests
  so any re-attempt has to answer them.
- fix(hooks): drop the undefined `\"` escape from the shell-parser awk bracket
  expression (#99). gawk warned `regexp escape sequence \" is not a known
  regexp operator` on every `hook-pre-tool` run, including runs that passed. The
  class already contains a literal backslash via `\\`, so it is unchanged.
- ci: remove the `codex-review` workflow. It has never produced a review in
  this repository: with no `OPENAI_API_KEY` Actions secret every step is
  skipped, the job reports success in a few seconds, and the feedback job is
  skipped for an empty message — so it read as a passing check while doing
  nothing. Codex review on pull requests comes from the ChatGPT Codex GitHub
  app and is unaffected. Dropping the workflow also stops Dependabot raising
  version bumps for an action that never runs; the README section documenting
  it is removed with it.
- feat(detection): extend the env template marker vocabulary with `tpl`/`tmpl`
  and accept `-`/`_` marker separators (`.env-example`, `.env_sample`,
  `.env.tpl`), matching the naming conventions measured on GitHub. The marker
  must still be final and the stem must stay an env family; `.env.default(s)`
  stays blocked because dotenv-defaults loads it at runtime.
- fix(detection): allow env source modules that carry exactly one intermediate
  segment between the `env`/`envrc` stem and a code extension, so ordinary
  committed files such as `env.d.ts`, `env.server.ts`, `env.config.ts`, and `env.spec.ts`
  are readable on both the Read and Bash gates. The final extension must still
  be code: data/config suffixes (`env.json`, `env.local.json`), extension-less
  names (`env.d`), the leading-dot runtime form (`.env.d.ts`), deny-listed
  ancestors, and custom deny policies all stay authoritative.
- feat(detection): block package-manager credential leak vectors. Deny-read now
  covers Bundler (`.bundle/config`), RubyGems (`.gem/credentials` and the XDG
  `gem/credentials` location), Cargo (`.cargo/credentials*`), Composer home
  `auth.json`, Maven `.m2/settings.xml`, Gradle `.gradle/gradle.properties`,
  `pip.conf`, Poetry `pypoetry/auth.toml`, and Terraform CLI credentials
  (`.terraformrc`/`terraform.rc`). Deny-bash now blocks credential dump
  commands that print stored auth with no path or token in the command text:
  `bundle config` reads (bare/`list`/`get`/legacy dotted-key read; `set` stays
  allowed and is gitleaks-scanned), `npm config get` of protected keys,
  `yarn config get` of npmAuthToken/npmAuthIdent (and the registry/scope maps
  that nest them), `git credential fill`/any-helper `get`, `pip config
  list|get`, `composer config` on credential keys or `--list`,
  `mvn help:effective-settings -DshowPasswords`, and
  `security find-(generic|internet)-password`; `gcloud auth
  print-refresh-token` joins the existing gcloud token alternation. The
  command patterns are hardened against realistic variants an agent may emit:
  tool aliases (`bundler`, `npm c`/`npm get`), version-suffixed binaries
  (`pip3.12`), leading global options between a binary and its subcommand
  (`npm --location=user config get`, `bundle config --parseable`,
  `bundle --verbose config`, `security -q`, `gcloud --quiet`), Composer's
  documented `global <command>` wrapper, which runs the same config read
  against COMPOSER_HOME where the stored OAuth token lives
  (`composer global config`), wrapper/PHAR invocation forms (`./mvnw`,
  `php composer.phar`), the direct `git-credential-<helper> get` executable,
  `pip config debug`, and `$(...)` subshell prefixes; pnpm `config list`
  (which, unlike npm, does not mask) is blocked, and coverage extends to
  pnpm/bun. The `mvn` and `composer` patterns are anchored so prose/filenames,
  value tokens like `repositories.bearer`, and the `showPasswords=false` safe
  default do not over-block. Adds deny-read for Bun's `.bunfig.toml`; uv and
  pnpm need no new path (env/.netrc and `.npmrc` respectively already cover
  them).
- feat(hooks): add a `UserPromptSubmit` prompt guard on both hosts. Secrets
  pasted into the user prompt (gitleaks rules or `KEY=value` assignment
  heuristic) are blocked before submission by default.
  `AGENT_GUARD_PROMPT_GUARD_MODE` selects `block` (default), `mask` (reserved;
  degrades to block because neither host lets a hook rewrite the submitted
  prompt), `warn` (pass through with a host-shaped visible notice), or `off`.
  The PII input gate (`AGENT_GUARD_PII_HOOK_MODE`) applies to prompts
  independently of the secret mode, and an invalid PII mode now fails loud on
  the prompt path too. `read_stdin` uses `cat` when available and prompts over
  the shared scan cap skip the super-linear assignment probe (gitleaks still
  applies; the skip follows `AGENT_GUARD_INFRA_FAILURE_MODE`), so a large
  pasted prompt cannot burn the host hook timeout into a silent fail-open.
  A prompt-path infrastructure notice is folded into the same response object
  as the mode-specific message: a hook may write only one top-level JSON
  document, and emitting the notice separately left two concatenated objects
  that a host parsing stdout as one document rejects, dropping the warning.
  The privacy policy now discloses that with the experimental
  `AGENT_GUARD_PII_PROVIDER=http` adapter in `AGENT_GUARD_PII_HOOK_MODE=block`,
  the complete text of every submitted prompt — not just tool-input text —
  is sent to `AGENT_GUARD_PII_REDACT_URL`.

- fix(detection): allow explicitly named env templates such as `sample.env`,
  `example.envrc`, `.flaskenv.example`, and `.dev.vars.example`, while blocking
  reverse/runtime forms including `local.env`, `env.local`, `env.preview`, and
  template-looking names whose final suffix is a runtime or backup marker;
  preserve custom/non-environment deny precedence and deny-listed ancestors,
  accept safely quoted Bash template paths, and keep source modules such as
  `config.env.ts` readable without opening `schema.env.json` data files.
- fix(runtime): keep plugin hooks and Claude shell integration on the
  version-independent `current/bin/agent-guard` path. Each plugin execution
  refreshes `current`, while hook and shell entrypoints fall back to the newest
  installed semantic version when symlinks are unavailable.
- test(hooks): lock in commit/push staged scans from the tool payload's target
  work directory, including linked worktrees and hook processes launched from
  a different sandbox cwd, so stale-runtime regressions cannot reintroduce the
  Codex block.
- fix(runtime): unify scanner-infrastructure failures behind
  `AGENT_GUARD_INFRA_FAILURE_MODE=open|closed` (default `open`). Hooks, `agx`,
  and transparent Claude command wrapping now warn once per session and follow
  the same selected policy; actual secret detections still always block.
- fix(detection): allow recognized checksum fields in `go.sum`,
  `package-lock.json`, `yarn.lock`, `Cargo.lock`, and `uv.lock` only when both
  the lockfile path and checksum-line shape match. Other lockfile content,
  including embedded credentials, remains scannable.
- fix(redaction): mask only the value token of a complete secret-bearing
  assignment. Metadata keys such as `password_policy`, prose such as
  `error: password: ...`, and text adjacent to a real value are preserved.
  Suffix-qualified credential keys (`AWS_SECRET_ACCESS_KEY_ID`,
  `API_KEY_VALUE`, `DB_PASSWORD_HASH`) and whitespace-prefixed colon
  assignments in log lines still mask.
- fix(pii): make the accepted PII provider values explicit (#52).

  `regex` remains the supported, local default. `http` is an experimental
  bring-your-own-endpoint adapter with no service-specific compatibility
  guarantee. Any other value fails closed instead of falling through to
  pass-through output. Existing endpoint-backed configurations that fail
  provider validation should set `AGENT_GUARD_PII_PROVIDER=http` and keep their
  existing `AGENT_GUARD_PII_REDACT_URL`. Rejected values are now reported
  exactly once.

- fix(hooks): prefix the Claude Code setup-skill invocation with a slash
  (#151). The degraded-session warning told Claude Code users to run
  `agent-guard:setup-agent-guard`; pasted verbatim that is ordinary prompt
  text, not a skill invocation. Claude Code exposes a plugin skill on the
  slash-command surface as `/plugin:skill`, which is how this plugin already
  writes its sibling skill `/agent-guard:setup-shell`. The degraded message
  and every Claude-facing doc reference now use `/agent-guard:setup-agent-guard`.
  The Codex form `$setup-agent-guard` is unchanged.

- fix(setup-shell): support a fish login shell and stop the permanent
  "command wrapping is not loaded" false positive (#139). The marker
  `AGENT_GUARD_SHELL_INIT_VERSION` only reaches `SessionStart` through the
  environment of the shell that *launched* the agent, so a fish (or other
  non-POSIX) login shell — and any GUI/IDE launcher — could never satisfy it,
  even though the agent's own bash/zsh shell snapshot did load the wrapping from
  the same rc. `SessionStart` now reads the managed rc block on disk before
  reporting missing setup, and checks that it can still *load* — the delimiters
  alone prove nothing, because the block's `eval` emits neither the wrapping nor
  the marker once the binary it resolves is gone. It replays the block's own
  resolution order (baked stable path, newest versioned plugin-cache binary,
  `agent-guard` on `$PATH`) with `stat`-level checks only: silent when setup
  demonstrably ran and still resolves (only the version-drift comparison is
  lost), the usual setup guidance when the block is absent, and a distinct
  `can no longer load` warning when the block is present but resolves nothing
  (cache updated, uninstalled, hand-edited) — that state leaves command output
  unmasked, so it must never be silent. `setup-shell` additionally writes the
  managed block to **both** `~/.bashrc` and `~/.zshrc` when either the process
  `$SHELL` or the account login shell is fish. Account lookup uses `getent
  passwd` on Linux and `dscl UserShell` on macOS, with a non-fatal process-shell
  fallback; this covers the standard skill path where Claude's Bash tool reports
  zsh even though passwd reports fish. The CLI also says plainly that no
  automatic `agx` or nudge exists at a fish prompt and prints an executable path
  for plugin-only installs where bare `agent-guard` is not on `PATH`. No
  fish-syntax marker is written or faked: claiming protection fish cannot
  provide would be worse than the warning it replaces.
- fix(hooks): report a scan that could not run distinctly from a detection
  (#137). A scanner precondition failure and a real detection previously looked
  identical — both printed and exited 2 — so an operator could not tell whether
  agent-guard had found something in their staged changes or had never managed
  to look. The message names the directory and the action instead of an internal
  subcommand; hook handling now follows the infrastructure policy above.

  CLI behaviour change: `agent-guard scan-staged` and `agent-guard
  scan-working-tree` invoked outside a git work tree now exit **3** rather than
  2. Everything in this repo treats non-zero as failure (the native pre-commit
  hook, the `make` targets, the verify command), so no consumer changes — but
  scripts that test for exactly 2 should be updated. Direct scan commands and
  native Git hooks still treat every non-zero result as uncleared.

## v3.0.0 - 2026-07-19

- feat!: simplify managed deployment to settings merge plus developer setup (#122)

Breaking changes (see the [upgrade guidance](README.md#upgrading-older-installations)):

- Removed the `managed-install.sh` entrypoint and the self-contained
  `managed-bootstrap.sh`, including the `managed-bootstrap.sh` /
  `managed-bootstrap.sh.sha256` release assets.
- Removed the Codex managed hook path (`deployment/codex-hook`,
  `deployment/codex-requirements.toml.template`); Codex users install the
  plugin through the standard install.
- Removed `setup-shell --prepend-path`.

## v2.2.0 - 2026-07-18

- feat: add self-contained managed bootstrap (#119)

## v2.1.0 - 2026-07-18

- feat: add managed deployment for Claude Code and Codex (#117)
- docs: pin community submission source (#116)
- docs: prepare Claude marketplace submission review (#115)
- docs: lead quick start with Claude Code and Codex (#54)
- ci: bump hashgraph-online/ai-plugin-scanner-action from 1.2.286 to 1.2.484 (#111)
- ci: bump openai/codex-action from 1.9 to 1.11 (#107)

## v2.0.1 - 2026-07-17

- fix(hooks): scan `NotebookEdit` cell content so secrets written to notebook cells are blocked (and PII when `AGENT_GUARD_PII_HOOK_MODE=block`) (#112)

## v2.0.0 - 2026-07-14

- feat(shell)!: make Claude command wrapping stable and default-on, with `--no-command-wrapping` and `AGENT_GUARD_COMMAND_WRAPPING=off` opt-outs
- feat(install): enable command wrapping from direct bootstrap and add `/agent-guard:setup-shell` for plugin installs
- docs: add the 1.x to 2.x migration guide and move GitHub Action examples to the preserved `v2` release line
- ci(release): verify publishing `v2` does not move the existing `v1` compatibility tag

## v1.10.1 - 2026-07-14

- fix(codex): verify the plugin-local binary, hook trust, and live host dispatch during guided setup
- fix(codex): use harmless dedicated sentinels for live PreToolUse and PostToolUse probes
- docs(codex): document wrapping-tool boundaries and require pre/post live probes
- fix(shell): mask bare `printenv NAME` values with their variable-name context

## v1.10.0 - 2026-07-13

- feat(codex): add guided dependency setup and host-native hook responses
- feat(shell): graduate the Claude bang-command guard to a supported opt-in

## v1.9.0 - 2026-07-07

- feat(plugin): warn on version drift between plugin hooks and the shell-integration CLI (#104)
- feat(bench): per-channel leak-prevention benchmark (#90)

## v1.8.0 - 2026-07-06

- feat(detection): catch low-entropy vendor-prefixed tokens by shape alone (#101)
- feat(detection): allow dotenv-style template files via suffix rule (#100)

## v1.7.1 - 2026-07-03

- fix(shell): make setup-shell rc line self-healing when the CLI leaves $PATH (#96)

## v1.7.0 - 2026-07-02

- feat(shell): resolve agent-guard without a PATH install for the bang guard (#94)

## v1.6.0 - 2026-07-02

- feat(shell): experimental opt-in bang-command guard (#92)

## v1.5.0 - 2026-07-01

- feat(shell): mask ! shell-escape output via agent-guard exec + shell-init (#86)
- feat(detection): broaden output secret recall (JWT, bearer, more env keys) (#85)

## v1.4.0 - 2026-07-01

- test: harden tests/run.sh temp files with mktemp (CWE-377) (#82)
- chore(changelog): drop stale Unreleased block ahead of v1.4.0 (#81)
- ci: bump actions/github-script from 7.1.0 to 9.0.0 (#71)
- ci: bump actions/checkout from 5.0.1 to 7.0.0 (#74)
- ci: bump openai/codex-action from 1.8 to 1.9 (#76)
- ci: bump hashgraph-online/ai-plugin-scanner-action (#75)
- docs: document shell-escape hook-bypass blind spot (#80)
- feat(agent-guard): mask PII in tool output via mask mode (#78)
- feat(agent-guard): mask secret-like values in tool output (#77)
- docs(readme): lead with a Claude Code quick start to lift install conversion (#73)
- feat(plugin): add Codex composer icon for Agent Guard (#72)
- ci: add HOL plugin scanner self-scan and harden CI workflows (#68)

## v1.3.8 - 2026-06-16

- docs: separate demo steps with blank lines for readability (#66)
- docs: render README badges in a single row (#65)

## v1.3.7 - 2026-06-16

- feat(agent-guard): rename Action to a unique GitHub Marketplace name (#63)

## v1.3.6 - 2026-06-16

- feat(agent-guard): unify positioning + Action branding for Marketplace publish (#61)
- fix(agent-guard): close fail-open gaps in hook input handling and deny-read Bash scan (#60)
- fix(agent-guard): calibrate secret-detection patterns (#59)

## v1.3.5 - 2026-05-24

- Merge pull request #57 from JeongJaeSoon/codex/plugin-layout-validation-ci
- Normalize plugin validation workflow names
- Tighten plugin root variable validation
- Split plugin layout validation steps
- Add plugin layout validation CI
- Merge pull request #56 from JeongJaeSoon/codex/codex-claude-plugin-hooks
- Align Codex hooks with plugin layout
- Use host-specific plugin hooks
- Improve Codex and Claude plugin hook compatibility
- feat: add PII filtering provider adapters (#51)
- [codex] Harden agent tool input scanning (#49)
- [codex] Add Codex code review workflow (#55)
- fix install hook quoting and docs

## v1.3.4 - 2026-05-09

- docs: clarify codex plugin hook setup (#46)
- ci: use checkout v5 (#45)

## v1.3.3 - 2026-05-09

- fix: include install script in release tarball (#43)

## v1.3.2 - 2026-05-09

- Fix real user install and verification flows
- simplify: narrow PostToolUse matcher, dedupe deny-read path, guard gitleaks version drift (#40)
- docs: fix v1 raw URL for gitleaks-checksum.sh after plugin restructure (#39)

## v1.2.1 - 2026-05-08

- fix(cli): follow symlinks when resolving SCRIPT_DIR (#34)

## v1.2.0 - 2026-05-08

- docs: restructure README around user task flow (#32)
- feat: add gitleaks-checksum helper (script + subcommand + slash command) (#31)
- refactor: simplify bin/agent-guard helper functions (#30)

## v1.1.2 - 2026-05-07

- feat(plugin): add /agent-guard:verify slash command (#26)
- chore(release): make release.yml idempotent on re-dispatch (#25)
- fix(release): bump VERSION constant in bin/agent-guard on release (#24)

## v1.1.1 - 2026-05-07

- Revert "chore(release): v1.1.1 (#20)" (#22)
- fix(release): build tarball outside the directory being archived (#21)

## v1.1.0 - 2026-05-07

- Revert "chore(release): v1.1.0 (#15)" (#17)
- fix(release): exclude tarball self-reference from tar input (#16)

## v1.0.2 - 2026-05-07

- fix(release): pick latest semver tag, ignore moving major tag (#10)
- chore(release): also bump marketplace.json plugin version (#9)
- docs: add Quickstart section with plugin install paths (#8)

## v1.0.1 - 2026-05-07

- chore(release): add automated release workflow (#5)
- simplify: remove scan_text_hook, fix sub-shell exit, drop make doctor, optimize deny-pattern checks (#4)
- chore: usability and robustness pass (#3)
- [codex] Add CI and clean public-readiness scan noise (#2)
- Harden against Bash/path bypass, Codex patch parsing, symlink, and action injection (#1)
