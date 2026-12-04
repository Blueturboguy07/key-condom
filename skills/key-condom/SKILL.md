---
name: key-condom
description: Move an API key or other secret between a web page, a .env file and a shell command with the `keycondom` CLI, so that the secret never enters the conversation. Use when a task needs to copy, paste, store or use an API key, token or password.
---

# Key Condom

Use `keycondom` each time you must move a secret. Never read, print, type or screenshot the secret.

## Rules

- If the shell does not find `keycondom`, use `~/.local/bin/keycondom`.
- Do not run `pbpaste`, `security find-generic-password`, `cat .env`, `printenv` or `echo $VAR` on a secret.
- Do not read the page text of a key. Click the "Copy" button of the page.
- Do not take a screenshot while a key shows in clear text, if you can prevent it.
- Each key expires after 15 minutes. Grab it again if it is expired.

## Sign in

If a command exits with code 3 and says "Sign in with publik first":

1. Tell the person that a sign-in window will open.
2. Run `keycondom login` with a timeout of 10 minutes. The person signs in. Do not type in that window.
3. Run your command again.

## Web page to web page

1. Click the "Copy" button next to the key.
2. Run `keycondom grab NAME --prefix sk-` (use the correct prefix, or omit `--prefix`).
3. Click the target field. The target app must be the front app.
4. Run `keycondom paste NAME`. Key Condom presses Cmd+V itself.
5. Read the reply. "Checked: the field holds the key" is the proof. Exit code 4 means the key did not arrive: click the field and run step 4 again.
6. Other replies: If it tells you to press Cmd+V, press Cmd+V in 30 seconds or less.

To find a field by its label: run `keycondom fields`, then `keycondom paste NAME --field "LABEL"`.
To read a key directly from a field: `keycondom grab NAME --field "LABEL"`.
A small condom animation shows on the screen during these steps. It is correct. Ignore it.

## Web page to env file

1. Click the "Copy" button next to the key.
2. Run `keycondom grab NAME`.
3. Run `keycondom write NAME --file /path/.env --var OPENAI_API_KEY`.

## Use the key in a command

```sh
keycondom run -e KEY=NAME -- sh -c 'curl -s -H "Authorization: Bearer $KEY" https://api.example.com/v1/models'
```

Use single quotes around the `sh -c` script. The output is masked.

## Other commands

- `some-cli make-key | keycondom grab NAME --stdin`
- `keycondom list`, `keycondom drop NAME`, `keycondom wipe`
- Add `--burn` to `paste` or `write` to delete the stored key after the use.
