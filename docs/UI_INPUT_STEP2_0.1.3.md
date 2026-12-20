# RMM Flix 0.1.3 — Step 2 input diagnosis

Reproduced with Windows mpv and an isolated catalog. The input probe used
mpv's `mouse` and `keypress` commands in a 1360×800 window; the
self-test also exercised a 2560×1440 fixture. Physical clicks and the
reported user's Windows setup were not verified.

| Suspected cause | Finding and evidence |
| --- | --- |
| a. Regions exist only for the hero | Not generally. Before the changes, nav and Info produced `hit=downloads` and `hit=details`. Two specific regions were missing: `FAIL search.back [clicks] region not registered` and `FAIL detail.quality [clicks] region not registered`. |
| b. Coordinate or DPI mismatch | Not reproduced. The mouse probe reported `mouse=131,626 hover=true size=1360x800`; the click log matched `x=131 y=626 osd=1360x800 window=1360x800 osd-dimensions=1360x800 draw=1360x800 dpi=1.250000`. The nav and Info probes also matched the OSD space. Do not add a DPI multiplier based on this run. |
| c. Scroll or zoom hit regions don't match | Confirmed for hover geometry. The old card region ended before the action strip's center: moving from the poster to the strip cleared hover and the click logged `hit=none`. The new card region spans the drawn, zoomed poster and action strip; the repeated probe logged `hit=download`. Both row arrows and the scrolled-row fixture pass. |
| d. Incorrect stacking order | Confirmed for overlapping controls, not for a universal invisible overlay. Restoring just the previous icon-first ordering in the overlap fixture gave `FAIL detail.close-over-card-action [clicks] center 940,98 hit=copy expected=pclose`. With popup-first dispatch, the same case passes. |
| e. uosc intercepts the click | Not reproduced. The probe showed `input-cursor=yes`, mouse movement updated `mouse-pos`, and the binding list had `uosc/__keybinding1@-1` versus `dhakaflix/df-mouse-left@29`. Clicks reached RMM Flix. The forced complex binding dispatches on release or a synthetic press; the playback Back binding no longer shares its name. |
| f. Handlers throw silently | No handler exception reproduced. The probe recorded `action=details ok`, `action=downloads ok`, and `action=pclose ok`. Handler wrappers now log the action and exception even when debug tracing is disabled. |

After the changes, the mpv input probe reached Search and returned using
`hit=search-back`. Tab, Right, and Enter produced
`hit=pclose ... source=keyboard`, followed by `action=pclose ok`.

`rmm-selftest all`: **189 PASS, 0 FAIL** at each of 1360×800 and 2560×1440.
That is 63 controls tested in handler, click-center, and keyboard modes.
Download dispatch was checked; an end-to-end file transfer is outside this step.
