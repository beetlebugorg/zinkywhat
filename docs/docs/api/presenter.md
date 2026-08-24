---
id: presenter
title: Presenter
sidebar_position: 4
---

# Presenter

Keeps your drawing loop and the display apart. You draw as often as you like;
a background worker sends frames to the panel as fast as it can manage.

The panel updates a few times a second. Your loop might run sixty times a
second. Without something in between, either your loop stalls or frames pile up
and you watch old ones go by. `Presenter` solves it by merging: frames drawn
while the panel is busy collapse into one, so what appears next is always the
newest picture.

## Using it

```zig
var pres = try zinkywhat.Presenter.init(gpa, &dev);
defer pres.deinit();

// Draw the first frame and sync it, then start clean.
drawEverything(&pres.canvas);
pres.prime();
_ = try dev.refreshFull();

try pres.start();

while (running) {
    drawEverything(&pres.canvas);
    try pres.present();       // returns straight away
}

pres.waitIdle();
pres.stop();
```

Draw into `pres.canvas`, never `dev.fb` — the worker owns that one.

## Methods

| Method | What it does |
|---|---|
| `init(gpa, dev)` | Creates the buffers |
| `start()` | Starts the worker thread |
| `present()` | Publishes the canvas; does not wait |
| `prime()` | Copies the canvas straight through without painting |
| `requestFull()` | Asks for a full repaint on the next update |
| `waitIdle()` | Blocks until the panel has caught up |
| `stop()` | Stops the worker and joins it |
| `snapshot()` | Current statistics |

`prime` exists for the first frame: it lines up all the buffers so your own
`refreshFull` leaves everything agreeing about what is on screen.

`requestFull` is how you clear accumulated residue. Pair it with
`canvas.markAllDirty()`:

```zig
if (frame % 30 == 0) {
    pres.canvas.markAllDirty();
    pres.requestFull();
}
```

## Statistics

```zig
const st = pres.snapshot();
```

| Field | Meaning |
|---|---|
| `presented` | Frames you handed over |
| `painted` | Frames that reached the panel |
| `coalesced` | Frames merged into a later update |
| `empty` | Frames that changed nothing |
| `last_flush_ns` | How long the last update took |
| `bytes_sent` | Total bytes over the wire |
| `regions_total` | Total rectangles sent |

`panelFps()` gives the sustained rate the display is actually achieving, as
opposed to how fast you are drawing.

## Errors

An error in the worker is held and returned by the next `present()`. The worker
keeps running, so one failed update does not end the loop.
