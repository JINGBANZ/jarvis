# Linux frontend

A small Python app (GTK 3) around the Swift server. It records the microphone and the speakers, takes a picture
of the screen when asked, and shows the overlay, the settings and past sessions. Everything else, such as echo
removal, transcription, coaching, keys and history, is in [`server/`](../../server), which it starts itself and
reaches only through [`server/API.md`](../../server/API.md).

```sh
./build.sh --run        # build and start it
./build.sh --install    # build it and add it to the applications menu
```

The script lists any missing packages and the command that installs them. The first build takes several minutes.

You can save your API key in the app. If you work on the code, you can put it in a `.env` file in the main folder
instead, which `--run` reads: `install -m 600 .env.example .env`. To spend little while you test, pick **GPT-6 Luna**
under Brain and **GPT Transcribe** under Transcription. They are the cheapest OpenAI models in the list.

## Using it

The settings open on the first start. Save an API key under **Connections** and press **Start Jarvis**. A ChatGPT or
Claude subscription can do the thinking, but transcription always needs a key. Afterwards everything is in the tray
menu. On a desktop without a tray, starting Jarvis a second time opens the settings again, which also lead to past
sessions and **Quit**.

| Shortcut | |
|---|---|
| Ctrl+Alt+J, E, K | Ask for a hint, an explanation, code |
| Ctrl+Alt+[ and ] | Earlier and later detail |
| Ctrl+Alt+, | Collapse or expand the box |
| Ctrl+Alt+. | Switch between automatic and manual coaching |
| Ctrl+Alt+N | New session |

Drag the box to move it and its edges to resize it. It never takes the keyboard from your program.

## Good to know

- **It needs an X11 session.** Wayland has no global shortcuts, tray icons or windows that stay on top.
- **Others can see the box when you share a whole screen**, because X11 can't hide a window from a recording. Share a
  single window instead. Pictures Jarvis takes never include the box.
- Not in this frontend: reviewing a session with another agent, updates, and shortcuts on mouse buttons.

## Files

| | |
|---|---|
| `app.py` | Joins the parts: the server's events in, the user's actions out |
| `server.py` | Runs `jarvis-server` and talks to it |
| `capture.py`, `screen.py` | Sound and pictures |
| `overlay.py`, `replies.py` | The box, and which detail it shows |
| `document.py`, `diagram.py` | Draw Markdown, code and diagrams |
| `settings.py`, `history.py`, `tray.py` | The other windows and the tray icon |
| `config.py` | What only this app remembers, in `~/.config/jarvis/linux.json` |

Run the tests with `python3 -m unittest` in this folder. `JARVIS_SERVER=<path>` starts another build of the server.
