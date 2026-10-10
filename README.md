# playconsolemcp

Google Play Console as an MCP server, in Lua, on
[RocksMCP](https://github.com/Servus-Altissimi/rocksmcp).

It talks to the Play Developer API and the Play Developer Reporting API
directly, with a service account. An agent can use it to edit store listings in
every language at once, roll a release out in stages, answer reviews, look into
crashes, and handle products, subscriptions and refunds.

Every write can be previewed with `dry_run`, and anything that cannot be undone
or reaches real users needs `confirm`.

## Install

You need Lua 5.4, luarocks, the OpenSSL headers, and a Google Cloud service
account with a JSON key. [`SETUP.md`](SETUP.md) explains how to get one, and an
agent can follow it for you.

```sh
git clone https://github.com/Servus-Altissimi/playconsolemcp.git
cd playconsolemcp
luarocks --lua-version 5.4 --tree .rocks make --deps-only
claude mcp add --scope user playconsolemcp -- "$PWD/bin/playconsolemcp"
```

## Configure

`~/.config/playconsolemcp/config.json`:

```json
{
  "default_profile": "main",
  "profiles": {
    "main": {
      "credentials": "~/.config/playconsolemcp/service-account.json",
      "package": "com.example.app",
      "developer_id": "1234567890"
    }
  }
}
```

Use one profile per app or service account. Every tool takes `profile` and
`package`, and falls back to the profile's own. `developer_id` is the number in
the console's URL, and only `users` needs it.

A field that a profile leaves out comes from the environment:

| Variable | Meaning |
|---|---|
| `PLAYCONSOLE_CONFIG` | Path of the config file |
| `PLAYCONSOLE_PROFILE` | Default profile |
| `PLAYCONSOLE_CREDENTIALS` | Path of the key, else `GOOGLE_APPLICATION_CREDENTIALS` |
| `PLAYCONSOLE_PACKAGE` | Default package |
| `PLAYCONSOLE_DEVELOPER_ID` | Developer account id |
| `PLAYCONSOLE_HTTP_TIMEOUT` | Seconds per call, default 60 |
| `PLAYCONSOLE_UPLOAD_TIMEOUT` | Seconds per upload, default 900 |

The key is read when a token is needed. Tools only ever return its email address
and project, and access tokens stay in memory.

## Tools

| Tool | |
|---|---|
| `status` | Checks the config, key, token and both APIs. Call it first |
| `profiles`, `apps` | Configured profiles, and the apps the account can see |
| `app_details` | Default language and contact details |
| `edits` | Open, check, compare, commit or discard an edit |
| `listings` | Title and descriptions per language, many at once |
| `images` | Store graphics: list, upload, delete |
| `testers` | Google Groups per testing track |
| `tracks` | Releases, promotion, staged rollouts, countries |
| `bundles`, `apks` | List and upload, and release in the same call |
| `deobfuscation_upload`, `internal_sharing_upload` | Mapping files, and test links |
| `reviews` | List, read, and reply to many at once |
| `vitals` | Crashes, ANRs, startup, wakelocks and memory, with the reports behind them |
| `products`, `subscriptions`, `base_plans`, `offers` | What the app sells |
| `purchases`, `orders`, `external_transactions` | Check, acknowledge, revoke, refund |
| `users`, `device_tiers`, `recovery` | Account access, tiered delivery, app recovery |

## How it behaves

Play keeps store changes in an edit until it is committed. A tool called without
`edit_id` opens an edit, makes its change and commits it, or throws the edit away
if something fails. With `edit_id` it only stages the change, and you commit
everything together with `edits`.

- `dry_run` returns the exact requests and changes nothing. It still reads, so the
  plan is worked out against the live app.
- `confirm` is needed to delete, refund, revoke or consume, to post review
  replies, to change who has access, and for anything on a production track.
- Tools that take a list report on each item, and one bad item does not stop the
  others.
- Results over 256 KB are refused with a hint on how to narrow them down.
- Buyer addresses are left out of orders.

App signing, the data safety form, expansion files and the older in-app product
calls are not covered.

## Development

```sh
luarocks --lua-version 5.4 --tree .rocks install busted
scripts/test.sh
```

The tests never touch the network. `scripts/live.sh` makes read-only calls to the
account of your default profile.
