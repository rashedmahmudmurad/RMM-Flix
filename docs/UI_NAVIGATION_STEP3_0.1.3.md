# RMM Flix 0.1.3 — Step 3 navigation

The player used separate state for folder history, Search, My List, and
popups. It now uses one page stack. Search returns to the prior page with
its existing items, selected item, layout, and scroll offsets. The common
top bar links to Home, Movies, TV Series, Browse, Search, My List,
Downloads, and Settings. Settings uses an in-app page with a button for
the existing Windows settings dialog.

## Windows mpv input run

Using an isolated catalog and mpv's input commands, all five Back inputs
returned Search to Home. Representative lines:

```text
click x=60 y=65 ... hit=search-back view=browse ... source=mouse
key=BS binding=df-back event=press
key=ESC binding=df-esc event=press
key=Alt+LEFT binding=df-alt-back event=press
key=MBTN_BACK binding=df-mouse-back event=press
nav page=home depth=0 selected=1 scroll=0
```

The same run covered Home → Downloads → Settings → Back → Downloads →
Home, and My List → Search → Back → My List. Physical mouse input and
visual appearance were not verified.

The fixture walked Home → Movies → English Movies → (2026) → Search,
confirmed that clearing the query stays in Search, returned to the folder
at selection 21 and scroll offset 15, and walked back through each parent.
It separately checked Home row restoration and Detail → Downloads →
Settings, including restoration of the Downloads page number.

`rmm-selftest all`: **192 PASS, 0 FAIL** at both 1360×800 and 2560×1440.
