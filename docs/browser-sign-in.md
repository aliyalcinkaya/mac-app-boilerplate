# Browser sign-in

Browser sign-in lets a person connect a service by signing in on the service's own page, instead of pasting a token. It is OAuth 2 with the authorization code flow and PKCE, in the browser window that macOS supplies. The app never sees the password.

## When to use it

| The service gives people | Use |
|---|---|
| A token they can copy from a settings page | `bearer` or `api_key`. It is the least work. |
| Only "Sign in with …" | Browser sign-in, `oauth` |
| A refresh token that changes on every use | Browser sign-in, `oauth`. A pasted `refresh_token` stops working after its first use with such a service. |

## How it goes

1. The person chooses Connect on the Integrations page.
2. The app opens the service's sign-in page with your client ID, the scopes, a state value and a PKCE challenge.
3. The person signs in and allows access.
4. The service sends the browser back to the app with a code.
5. The app checks the state, swaps the code for tokens, and keeps them in the Keychain.
6. Before a sync the app gets a fresh access token with the refresh token when the old one has run out.

## Set it up

### 1. Register a client with the service

Every service has a page for this. It is often called "OAuth apps" or "Developer settings". Choose the kind for desktop or native apps when the service offers one.

Give it the address to send people back to. It depends on the connector:

| Connector | Address to register |
|---|---|
| A connector file, and GitHub | `http://127.0.0.1/`, without a port |
| A connector in Swift that does not set `redirect` | `<URL_SCHEME>://oauth` |

For the first, the app picks a new port for each sign-in, so the service has to ignore the port. For the second, `URL_SCHEME` is the value in `App.env`: the Starter app has `starter://oauth`, and a preview build `starter-preview://oauth`, so register that one too if you test with previews.

Some services refuse addresses that do not start with `http`. A connector in Swift can [use the first one too](#the-http-address-in-swift).

### 2. Say who supplies the client

There are two ways, and you choose per service.

**You supply it.** Put the client in `App.env`:

```bash
OAUTH_CLIENTS="github=<client id>:<client secret>"
```

The name before `=` is the connector's id. Leave out `:<client secret>` for a service that needs none. Several services go in the same value with spaces between them.

Anyone who has the app can read this value. Only use a client that is made for desktop apps, where the service does not treat the secret as a secret. The app reads it from itself and does not copy it to the Keychain, so it still works after Delete all my data.

**The person supplies it.** Leave the service out of `OAUTH_CLIENTS`. The connect sheet then asks the person for a client ID, and for a secret when the service needs one, with a link to the page where they register it. This suits tools for developers, and services that do not allow one client for many people.

### 3. Declare it in the connector

In a connector file:

```json
"auth": { "type": "oauth" },
"oauth": {
  "authorize": "https://example.com/oauth/authorize",
  "token": "https://example.com/oauth/token",
  "register": "https://example.com/settings/developers",
  "scopes": ["read"],
  "secret": true
}
```

| Part | What it says |
|---|---|
| `authorize` | The page where the person signs in |
| `token` | Where the app swaps the code for tokens |
| `register` | The page where a client is registered. The connect sheet links to it. Optional. |
| `scopes` | What the app asks for. Ask for the least that the sync needs. |
| `secret` | Whether the service needs a client secret |
| `basic` | `true` for a service that takes the client only in the Authorization header. Optional. |

In a connector written in Swift, the same goes in an `OAuthProvider`. `GitHubConnector.swift` is the example:

```swift
auth: .oauth(OAuthProvider(
    authorizeURL: URL(string: "https://example.com/oauth/authorize")!,
    tokenURL: URL(string: "https://example.com/oauth/token")!,
    scopes: ["read"],
    needsClientSecret: true,
    registerURL: URL(string: "https://example.com/settings/developers")))
```

Extra parameters that a service wants on its sign-in page go in the query of the authorize address.

### The http address in Swift

Connector files and GitHub always use the http address. For a connector of your own in Swift, set `redirect: .loopback` in the `OAuthProvider`. The app then listens on `http://127.0.0.1/` on a port that it picks anew for each sign-in. Register the address without a port. That works with services that ignore the port of such an address, as the OAuth rules for desktop apps say they should.

## What is kept, and where

| What | Where |
|---|---|
| Access token and refresh token | The Keychain, through `SecretStore` |
| A client that the person typed | The Keychain |
| A client from `OAUTH_CLIENTS` | Inside the app. It is not a secret. |
| The code, the state and the PKCE value | In memory, for one sign-in |

When an access token ends during a sync, a connector file gets the next one and goes on with the same page, as often as it needs. A connector of your own in Swift starts its sync again, once. When a second token ends too, the sync stops with "Sign-in expired", and the person presses Reconnect.

A service that gives no refresh token has nothing to renew, so there a sync has to end before the token does. Give a large table a `window`, so that the next sync goes on from there and not from the start. This works when the reply to `check` says whose account it is.

Tokens are never in exports, backups, diagnostics or logs. The MCP helper never reads them: when it needs a sync, it queues a job and the app runs it.

## When it goes wrong

| What the person sees | Why | What to do |
|---|---|---|
| The browser says the address is not allowed | The address at the service does not match | Register the address from step 1 exactly |
| The browser comes back and nothing happens | Another app has taken the same URL scheme | Choose a `URL_SCHEME` that is yours alone |
| "Sign-in expired" after some days | The service no longer accepts the refresh token | The person presses Reconnect |
| The service answers that the client is wrong | The service wants the client in the Authorization header | Set `basic` to `true` |
| A sign-in that was left open fails | A code works once and for a short time | Start the sign-in again |

## Check it

`scripts/swiftw test --filter ShellIntegrationsTests` runs the sign-in against a server on the Mac. It never opens a browser and never calls a real service. For the real thing, build a preview, connect with your own account, and sync once.
