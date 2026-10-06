# playconsolemcp

Google Play Console as an MCP server, in Lua, on [RocksMCP](../rocksmcp).
It talks to the Google Play Developer API (androidpublisher v3) and the Play
Developer Reporting API directly with a service account. No CLI, no Node, no
Google client library.

Store listings, graphics, app details, release tracks and staged rollouts,
bundle and APK uploads, internal sharing, reviews and replies, Android vitals,
one-time products, subscriptions, base plans, offers, purchases, orders,
external transactions, users and grants, device tiers and app recovery.

## Requirements

- Lua 5.4 and luarocks, OpenSSL headers (luasec and luaossl build against them)
- A Google Cloud service account with a JSON key, invited in the Play Console
  (Users and permissions) with the permissions the tools you use need, and
  the Google Play Android Developer API and Play Developer Reporting API
  enabled on its project

## Install

```sh
cd playconsolemcp
for r in dkjson luasocket luasec luaossl rocksmcp; do
  luarocks --lua-version 5.4 --tree .rocks install $r
done
```

## Configure

`~/.config/playconsolemcp/config.json` (or `$XDG_CONFIG_HOME/...`, or
`$PLAYCONSOLE_CONFIG`):

```json
{
  "default_profile": "main",
  "profiles": {
    "main": {
      "credentials": "~/.config/gpc/service-account.json",
      "package": "com.example.app",
      "developer_id": "1234567890"
    }
  }
}
```

One profile per service account or app. Every tool takes `profile` and
`package`; both default from the profile. `developer_id` (the number in the
console URL `play.google.com/console/developers/<id>`) is only needed by
`users`.

Environment variables (all optional; a profile's own fields win):

| Variable | Meaning |
|---|---|
| `PLAYCONSOLE_CONFIG` | config file path |
| `PLAYCONSOLE_PROFILE` | default profile |
| `PLAYCONSOLE_CREDENTIALS` | service-account key path (else `GOOGLE_APPLICATION_CREDENTIALS`) |
| `PLAYCONSOLE_PACKAGE` | default package |
| `PLAYCONSOLE_DEVELOPER_ID` | developer account id |
| `PLAYCONSOLE_HTTP_TIMEOUT` | seconds per API call (default 60) |
| `PLAYCONSOLE_UPLOAD_TIMEOUT` | seconds per upload (default 900) |
| `PLAYCONSOLE_API_ROOT`, `PLAYCONSOLE_REPORTING_ROOT` | API origins (https only) |

The key file is read when a token is needed and nothing from it but the
service-account email is ever returned. Access tokens live in memory only.

Register with Claude Code:

```sh
claude mcp add -s user playconsolemcp -- /path/to/playconsolemcp/bin/playconsolemcp
```

## Tools

| Tool | Does |
|---|---|
| `status` | checks config, key, token, both APIs; call first |
| `profiles`, `apps` | configured profiles; apps the account can see |
| `app_details` | default language, contact email, phone, website |
| `edits` | create, get, validate, commit, delete, diff an edit session |
| `listings` | per-locale title and descriptions; bulk update and delete |
| `images` | list, bulk upload, delete store graphics |
| `testers` | Google Groups per testing track |
| `tracks` | releases per track, promote, staged rollout halt / resume / complete / set_rollout, country availability |
| `bundles`, `apks` | list, find, upload (and release on a track in the same commit) |
| `deobfuscation_upload`, `internal_sharing_upload` | mapping files; internal sharing links |
| `reviews` | list, get, bulk reply |
| `vitals` | crash, ANR, startup, wakeup, wakelock, LMK, memory, error metrics; issues and reports; anomalies |
| `products`, `subscriptions`, `base_plans`, `offers` | the monetization catalogue |
| `purchases`, `orders`, `external_transactions` | verify, acknowledge, consume, revoke, refund |
| `users`, `device_tiers`, `recovery` | account access, tiered delivery, app recovery |

How the tools behave:

- **Edits.** Store data changes inside an edit. A tool given `edit_id` stages
  its change there and leaves committing to `edits`; without one it opens an
  edit, applies, and commits in the same call, or discards the edit and says
  so when anything fails. A write that changes nothing commits nothing.
- **dry_run** on every write returns the exact requests (method, URL, body,
  file) and sends no change. Reads still run, so the plan is computed against
  the live state.
- **confirm=true** is required for anything irreversible or user-facing:
  deletes, refunds, revokes, consumes, public review replies, anything on the
  production track, user access changes.
- **Bulk first.** Listings, images, review replies, products, subscriptions,
  offers and orders take arrays and report per-item results; one bad item does
  not stop the rest.
- **Untrusted text.** Review text, listing text and crash reports are user
  content and are labelled as data. Long text is cut UTF-8 safe in lists, and
  any result over 256 KB is refused with a hint to narrow it.

## Test

```sh
luarocks --lua-version 5.4 --tree .rocks install busted
scripts/test.sh      # offline: the http seam is stubbed, no account needed
scripts/live.sh      # opt-in: read-only calls against the default profile
```

## Not exposed

App signing enrolment and key rotation, the third-party app store program,
the data safety form, APK expansion files and externally hosted APKs,
generated and system APK downloads, and the legacy in-app products and v1
subscription cancel and defer calls. The design doc in `docs/mcp/` says why.
