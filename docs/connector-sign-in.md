# Signing in to connected apps

How Lintel's OAuth sign-in comes back to the Mac, what the website's client metadata document must list, and what is known about Google's client secret. The code is `Sources/LintelConnectors/OAuth/` (spec `.ai/specs/2026-12-09-post-meeting-actions.md`, "Network and secrets", step 3.1).

## Redirect addresses

Lintel opens the app's sign-in page in the user's browser and listens on this Mac, on `127.0.0.1` and `::1`, for one `GET /callback`. The address it sends as `redirect_uri` is always one of these two, with a port that the system picks for each sign-in from its dynamic range (49152 to 65535):

| `redirect_uri` | Used for |
|---|---|
| `http://127.0.0.1:<port>/callback` | every app by default, Google and MCP servers included |
| `http://localhost:<port>/callback` | only an app that registers nothing else (Microsoft) |

`http://[::1]:<port>/callback` is never sent. Lintel listens on `::1` because a browser may resolve `localhost` to it.

## For the website: `client-metadata.json` (web step 0.2b)

The redirect addresses for the document at `https://lintelapp.com/client-metadata.json`, without a port. `LoopbackRedirectListenerTests` fails when this list and the code differ.

```json
{
  "redirect_uris": [
    "http://127.0.0.1/callback",
    "http://localhost/callback"
  ]
}
```

- **Why no port:** the port is new for every sign-in. RFC 8252, section 7.3, says: "The authorization server MUST allow any port to be specified at the time of the request for loopback IP redirect URIs". That rule names the IP address, not `localhost`, so `http://127.0.0.1/callback` comes first and is the one Lintel sends to MCP servers.
- **Other fields that follow from the code:** `"grant_types": ["authorization_code"]`, `"response_types": ["code"]`, `"token_endpoint_auth_method": "none"` (a public client with PKCE). `"application_type": "native"` belongs to dynamic registration (MCP specification of 2026-07-28, "Application Type and Redirect URI Constraints"); listing it here too is optional. Include `"refresh_token"` in `grant_types`: `OAuthTokenRefresher` (step 3.2) uses that grant. `client_id` is the document's own address, exactly. The website owns the names and links.
- **Not checked:** whether each server (Linear, Zapier) follows that port rule. The MCP specification of 2026-07-28 has a server compare the address with the listed ones, and its example lists a fixed port. A server that compares the port too would refuse Lintel; then Lintel needs a fixed port for that server and this list needs that address. Check it with the real servers before the app version with MCP sign-in is released (step 5.2).

## Google and the client secret

Read on 2026-12-18. **Whether Google's token endpoint accepts a desktop client without its secret has not been tried**: that needs a registered client and a real sign-in.

- [OAuth 2.0 for iOS & Desktop Apps](https://developers.google.com/identity/protocols/oauth2/native-app) (last updated 2026-12-10), the table of the code exchange: "`client_secret` Optional. The client secret obtained from the Cloud Console Clients page." The table of the token refresh says the same.
- The same page, on creating a desktop client: "Your client ID and client secret are generated and displayed in the Google Cloud console. Desktop apps are public clients and cannot keep secrets confidential. Always use PKCE".
- [Using OAuth 2.0 to Access Google APIs](https://developers.google.com/identity/protocols/oauth2): "The process results in a client ID and, in some cases, a client secret, which you embed in the source code of your application. (In this context, the client secret is obviously not treated as a secret.)"

So the documentation calls it optional, and Lintel sends none unless `OAuthPKCEClient.signIn` is given one. No secret is in this repository. If the first real sign-in (step 4.1) shows that Google refuses without it, the owner decides whether Lintel uses one and where it comes from.
