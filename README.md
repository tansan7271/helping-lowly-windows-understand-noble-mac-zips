# helping-lowly-windows-understand-noble-mac-zips

[English](#english)

맥에서 압축한 과제를 윈도우에서 열었더니 "압축(ZIP) 폴더가 올바르지 않습니다"가 뜨거나, 7-Zip으로 풀었더니 한글 이름이 `ㄱㅏㄴㄷㅏ`처럼 쪼개져 나온 적 있나요? 이 앱을 설치하면 Finder 우클릭 메뉴에 **윈도우용으로 압축**이 생깁니다. 이걸로 만든 zip은 윈도우 기본 압축 풀기로도 한글 이름 그대로 풀립니다.

## 쓰는 법

1. [Releases](../../releases/latest)에서 zip을 받아 풀고, 앱을 **응용 프로그램** 폴더로 옮깁니다.
2. 앱을 **한 번 직접 엽니다.** 처음에는 macOS가 막을 거예요 (아래 "처음 열 때" 참고). 열리면 쓰는 법 안내 창이 뜹니다.
3. 이제 Finder에서 파일이나 폴더를 우클릭하고 **윈도우용으로 압축**을 고르면 됩니다. 메뉴 맨 아래나 "서비스"(또는 "빠른 동작") 안에 있어요.
   - 파일을 앱 아이콘 위로 끌어다 놓아도 되고, 앱을 열어서 "파일·폴더 고르기…"를 눌러도 됩니다.
4. 진행 막대가 뜨고, 끝나면 결과가 나옵니다. zip은 고른 것 바로 옆에 생깁니다 (`폴더 이름.zip`).

앱은 평소에 떠 있지 않습니다. 메뉴를 고르면 잠깐 켜졌다가 결과 창을 닫으면 꺼집니다.

### 처음 열 때

개인이 만든 앱이라 Apple 공증을 받지 않았습니다. 그래서 처음 열면 "열 수 없습니다" 또는 "확인할 수 없습니다"라는 경고가 뜹니다.

- **시스템 설정 → 개인정보 보호 및 보안**으로 가서, 아래쪽 이 앱 이름 옆의 **그래도 열기**를 누릅니다.
- 또는 터미널에서: `xattr -dr com.apple.quarantine /Applications/helping-lowly-windows-understand-noble-mac-zips.app`

### 우클릭 메뉴에 안 보이면

- 앱을 한 번 직접 열었는지 확인하세요.
- **시스템 설정 → 키보드 → 키보드 단축키… → 서비스 → 파일 및 폴더**에서 "윈도우용으로 압축"이 켜져 있는지 확인하세요.
- 그래도 안 보이면 로그아웃했다 다시 들어오세요.

## 무엇을 고치나

Finder의 "압축"이 만든 zip에는 윈도우와 안 맞는 점이 세 가지 있습니다.

| 문제 | 윈도우에서 생기는 일 | 이 앱이 하는 일 |
|---|---|---|
| 파일 이름이 UTF-8이라는 표시(zip 일반 목적 비트 11)가 없음 | 기본 압축 풀기가 이름을 CP949로 읽다가 "올바르지 않습니다"로 거부 | 영어·숫자가 아닌 이름에 UTF-8 표시를 켭니다 |
| 한글이 자음·모음이 나뉜 형태(NFD)로 들어감 | 7-Zip 등에서 `ㄱㅏㄴㄷㅏ`처럼 쪼개져 보임 | 합친 형태(NFC)로 바꿉니다 |
| `.DS_Store`, `__MACOSX/._*` 같은 맥 전용 파일이 섞임 | 쓸데없는 파일이 같이 풀림 | 뺍니다 |

그리고:

- 다 만든 뒤 따로 풀어서 원본과 이름·내용이 모두 같은지 확인하고, 결과를 알려 줍니다.
- 윈도우에서 쓸 수 없는 이름(`< > : " | ? * \`, 끝의 점·공백, `CON` 같은 예약어)이 있으면 경고합니다.
- 큰 파일도 1MB씩 처리해서 메모리를 많이 쓰지 않습니다. 반쯤 만든 파일이나 임시 파일은 남기지 않습니다.
- 이 zip을 맥에서 Finder로 풀면 한글 이름이 다시 맥 방식으로 바뀌어 나옵니다. 맥에서 채점해도 괜찮아요.

같은 구조로 만든 zip이 한국어 Windows 11 기본 압축 풀기와 7-Zip에서 한글 이름 그대로 풀리는 걸 확인했습니다.

## 한계

- 4GB가 넘는 압축은 아직 못 만듭니다.
- 바로가기(심볼릭 링크)는 담지 않습니다.
- 압축과 검증을 하는 동안 원본 크기의 두 배쯤 되는 디스크 공간을 잠깐 씁니다.
- macOS 13 이상. Apple Silicon과 Intel Mac 모두에서 돌아가지만, Apple Silicon Mac에서만 직접 써 봤습니다.

## 직접 빌드하기

Xcode 없이 Command Line Tools(`xcode-select --install`)만 있으면 됩니다.

```sh
git clone https://github.com/tansan7271/helping-lowly-windows-understand-noble-mac-zips.git
cd helping-lowly-windows-understand-noble-mac-zips
./build.sh install   # 빌드해서 /Applications에 넣고 한 번 엽니다
```

권한을 요청하지 않고, 네트워크에 연결하지 않습니다. 코드 주석은 한국어입니다. Claude Code로 만들었습니다.

## 라이선스

MIT. [LICENSE](LICENSE)를 보세요.

---

## English

Ever zipped something on a Mac, only to have Windows say "The Compressed (zipped) Folder is invalid", or have 7-Zip show Korean (or other non-Latin) file names broken into pieces? This app adds **윈도우용으로 압축** ("Compress for Windows") to the Finder right-click menu. Zips made with it open with the built-in Windows extractor, names intact.

**Install:** download the zip from [Releases](../../releases/latest), move the app to Applications, and open it once. It is not notarized, so macOS blocks the first launch: go to System Settings → Privacy & Security and click **Open Anyway** (or run `xattr -dr com.apple.quarantine` on the app). Then right-click files or folders in Finder and choose the menu item (at the bottom of the menu or under Services / Quick Actions). You can also drop files on the app icon.

**What it fixes:** Finder's zips leave out the UTF-8 file name flag (general purpose bit 11), so Windows reads names in the local code page and rejects the archive. They also store names in decomposed Unicode (NFD), which other tools show as separate jamo. This app writes names in NFC with the UTF-8 flag, leaves out `.DS_Store` and `__MACOSX` files, warns about names Windows can't use, and unpacks the result again to check every name and byte against the originals.

**Limits:** archives must be under 4 GB; symbolic links are skipped; macOS 13 or later. The UI is in Korean.

**Build:** `./build.sh install` with the Command Line Tools. No permissions, no network access. MIT license. Built with Claude Code.
