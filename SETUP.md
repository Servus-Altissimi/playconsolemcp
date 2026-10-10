# Setup: playconsolemcp

Set this up for me. This is a Lua MCP server for the Google Play Console. Do the
following from the directory this file is in. Never print the service account key or
any part of it, and never copy it into this directory.

## 1. Prerequisites

- Lua 5.4 as `lua5.4`, and luarocks. If Lua 5.4 has another name, change the first
  line of `bin/playconsolemcp`.
- A C compiler and the OpenSSL headers (`libssl-dev`, `openssl-devel` or `openssl`,
  depending on the system).

## 2. Install the dependencies

```sh
luarocks --lua-version 5.4 --tree .rocks make --deps-only
```

They go in `.rocks` in this directory, so do not move or delete it afterwards.

## 3. Get a service account key

I have to do this part in the browser. Take me through it one step at a time, and
skip it if I already have a key:

1. In the Google Cloud console, pick or create a project and enable the **Google Play
   Android Developer API** and the **Google Play Developer Reporting API**.
2. Create a service account in that project, and a JSON key for it.
3. In the Play Console, open **Users and permissions** and invite the service
   account's email address. Give it only the permissions I want to use.

Then move the downloaded key and lock it down:

```sh
mkdir -p ~/.config/playconsolemcp
mv DOWNLOADED_KEY.json ~/.config/playconsolemcp/service-account.json
chmod 600 ~/.config/playconsolemcp/service-account.json
```

## 4. Write the config

Ask me for the package name of my app, and for the developer id if I want to manage
users (the number in `play.google.com/console/developers/NUMBER`). Write
`~/.config/playconsolemcp/config.json`:

```json
{
  "default_profile": "main",
  "profiles": {
    "main": {
      "credentials": "~/.config/playconsolemcp/service-account.json",
      "package": "PACKAGE_NAME",
      "developer_id": "DEVELOPER_ID"
    }
  }
}
```

Leave `developer_id` out if I do not need it.

## 5. Register the server

Add a stdio server named `playconsolemcp` to the config of the MCP client I use. The
command is the full path of `bin/playconsolemcp`, without arguments.

## 6. Verify

Restart the client and call `status`. Every check should pass. A new service account
can take a while to get access, so if only the Publisher API check fails, try again
later before changing anything.

Do not call a tool that writes to test the setup.
