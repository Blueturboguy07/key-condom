# Key Condom

Key Condom moves an API key from A to B for an agent. The agent never sees the key.

![Key Condom stretches over a token field and takes the characters](docs/grab.png)

The picture is from the automated test. The token in it is fake.

- One Python file (standard library only) and one native helper for the animation: Swift on macOS, C# on Windows.
- A clear plastic condom hovers on the screen. It wraps the key and goes into the field with it.
- The key stays in the macOS Keychain. On Windows it stays in a file that Windows encrypts for your account (DPAPI).
- Key Condom sends no key to any server.
- The bug button opens Report a Bug. A report holds your text, your pictures and the lines that the page shows. It holds no key, no name of a key, no clipboard text and no log.
- Each command prints the name and the length of the key. It never prints the key.
- A key deletes itself after 15 minutes.

## Install

```sh
chmod +x keycondom.py
ln -sf "$PWD/keycondom.py" ~/.local/bin/keycondom
keycondom setup    # builds the animation, asks for the Accessibility permission
keycondom demo     # shows the animation with a fake key
```

## Sign in with publik

Key Condom opens with Sign in with publik. It uses no AI and it costs nothing.

1. Run `keycondom login`. A sign-in window of Key Condom opens. No browser opens.
2. Sign in. The window closes.

Facts:

- Each command stops with exit code 3 until a person is signed in.
- Key Condom asks publik again each 12 hours. After the first sign-in it also works when publik is not reachable.
- `publik.py` is the publik module (sign-in and usage counting). `publik-app-token.txt` is the app token of the listing.
- A copy with no `publik-app-token.txt` has no gate.

## Commands

| Command | Function |
| --- | --- |
| `keycondom grab NAME` | Stores the clipboard as `NAME`. Clears the clipboard. |
| `keycondom grab NAME --prefix sk-` | Same. Refuses a value that does not start with `sk-`. |
| `some-cli make-key \| keycondom grab NAME --stdin` | Stores a key from a pipe. |
| `keycondom grab NAME --field LABEL` | Reads the key directly from a field of the front app. |
| `keycondom paste NAME` | Pastes the key into the focused text field of the front app. |
| `keycondom paste NAME --field LABEL` | Finds the field by its label, gives it the focus, pastes the key. |
| `keycondom paste NAME --manual` | Puts the key on the clipboard for 30 seconds. You press Cmd+V. |
| `keycondom fields` | Lists the text fields of the front app (labels only). |
| `keycondom write NAME --file .env --var OPENAI_API_KEY` | Writes `VAR=key` into an env file. |
| `keycondom run -e VAR=NAME -- CMD` | Runs `CMD` with the key in `$VAR`. Masks the key in the output. |
| `keycondom login` | Opens the Sign in with publik window. |
| `keycondom report` | Windows: opens the window Report a Bug. On the Mac, use the bug button of the app. |
| `keycondom list` | Shows names, lengths and expiry times. |
| `keycondom drop NAME` / `keycondom wipe` | Deletes one key / all keys. |

`paste` and `write` accept `--burn`. `--burn` deletes the stored key after the use.

## Browser procedure for an agent

1. Click the "Copy" button next to the key in the browser. Do not read the page text of the key.
2. Run `keycondom grab mykey --prefix sk-`.
3. Go to the target field and click it.
4. Run `keycondom paste mykey`. If the reply tells you to press Cmd+V, press Cmd+V.

## The animation

1. A red foil pouch shows at the top right corner. A tear runs across it on a slant, and the strip snaps off with three short lines. The rolled condom comes out.
2. The condom flies to the key. Scissors cut a dashed line round the key, and the characters come loose.
3. The characters fly up into a heap. The condom rolls down over them.
4. The condom shakes. The letters, numbers and dashes jumble in the soft film.
5. The condom hovers at the corner with the characters inside.
6. At `paste`, the field lights up. The condom turns inside out through its own rim and pours the characters into the field. Key Condom presses Cmd+V.
7. When no key is stored, a bin shows at the corner. The condom is thrown in, and the lid shuts.

Facts:

- The characters in the animation are random. The animation gets the length of the key only, never the key.
- Key Condom finds the field with the macOS Accessibility API. Thus it works in each app that has standard text fields.
- Key Condom presses Cmd+V only if a text field of a different app has the focus. It never pastes into the terminal of the agent.
- The window of the animation lets all clicks through. It closes when no key is stored.
- Set `KEYCONDOM_NO_CLAW=1` to turn the animation off.

## Use a key in a shell command

```sh
keycondom run -e KEY=mykey -- sh -c 'curl -s -H "Authorization: Bearer $KEY" https://api.example.com/v1/models'
```

Use single quotes. Then `sh` expands `$KEY` inside Key Condom, not in the shell of the agent.

## Limits

Key Condom prevents accidental exposure. It does not stop an agent that looks for the key on purpose.
An agent with a shell can run `pbpaste`, `security find-generic-password`, or `cat .env`.
A screenshot of a page that shows the key in clear text also exposes the key.
