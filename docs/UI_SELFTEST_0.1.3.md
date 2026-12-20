# UI self-test baseline — RMM Flix 0.1.3, Step 1

Ran `script-message rmm-selftest all 2560 1440` in Windows mpv, using an isolated fixture. **119 passed, 3 failed** across 61 controls and two modes.

Work list: Search Back has no registered control. The detail quality handler selects the expected quality, but the popup did not register a clickable quality region in this fixture.

These checks cover Lua dispatch and click-center routing, not Windows input delivery, screen pixels, playback, transfers, or clipboard I/O.

| Control | Handler | Click center |
| --- | --- | --- |
| nav.home | PASS | PASS |
| nav.movies | PASS | PASS |
| nav.tv-series | PASS | PASS |
| nav.my-list | PASS | PASS |
| nav.search | PASS | PASS |
| nav.downloads | PASS | PASS |
| hero.play | PASS | PASS |
| hero.info | PASS | PASS |
| hero.my-list | PASS | PASS |
| hero.download | PASS | PASS |
| hero.copy-link | PASS | PASS |
| hero.previous | PASS | PASS |
| hero.next | PASS | PASS |
| card.play | PASS | PASS |
| card.my-list | PASS | PASS |
| card.download | PASS | PASS |
| card.copy-link | PASS | PASS |
| card.open | PASS | PASS |
| row.previous | PASS | PASS |
| row.next | PASS | PASS |
| detail.play | PASS | PASS |
| detail.my-list | PASS | PASS |
| detail.download | PASS | PASS |
| detail.copy-link | PASS | PASS |
| detail.quality | PASS | FAIL — region not registered |
| detail.close | PASS | PASS |
| search.home | PASS | PASS |
| search.my-list | PASS | PASS |
| search.bookmark | PASS | PASS |
| search.view | PASS | PASS |
| search.refresh | PASS | PASS |
| search.settings | PASS | PASS |
| search.field | PASS | PASS |
| search.back | FAIL — region not registered | FAIL — region not registered |
| search.result-play | PASS | PASS |
| search.result-bookmark | PASS | PASS |
| search.result-download | PASS | PASS |
| search.result-copy | PASS | PASS |
| my-list.back | PASS | PASS |
| playback.back | PASS | PASS |
| download.close | PASS | PASS |
| download.previous | PASS | PASS |
| download.next | PASS | PASS |
| copy.close | PASS | PASS |
| copy.previous | PASS | PASS |
| copy.next | PASS | PASS |
| downloads.close | PASS | PASS |
| downloads.previous | PASS | PASS |
| downloads.next | PASS | PASS |
| download.choose-file | PASS | PASS |
| download.change-folder | PASS | PASS |
| download.cancel | PASS | PASS |
| download.confirm | PASS | PASS |
| copy.choose-file | PASS | PASS |
| copy.copy-one | PASS | PASS |
| copy.copy-all | PASS | PASS |
| downloads.pause | PASS | PASS |
| downloads.resume | PASS | PASS |
| downloads.cancel | PASS | PASS |
| downloads.open-folder | PASS | PASS |
| downloads.play | PASS | PASS |
