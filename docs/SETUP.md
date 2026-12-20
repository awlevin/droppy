# One-time setup

Everything here is done once, in a browser, about 15 minutes in all. Nothing in this
list ever needs a password or key pasted into a chat or committed to the repo: keys go
straight into GitHub secrets.

## 1. Register the app's bundle ID (developer.apple.com)

Certificates, IDs & Profiles → Identifiers → **+** → App IDs → App.

- Description: `Droppy`
- Bundle ID: **Explicit**, `com.awlevin.droppy`
- Capabilities: tick **Time Sensitive Notifications**. Leave everything else off.

The widget extension's ID (`com.awlevin.droppy.widgets`), certificates and profiles
are created automatically by the build.

While you're there, note your **Team ID** (Membership details, 10 characters).

## 2. Create the app record (appstoreconnect.apple.com)

Apps → **+** → New App.

- Platform: iOS
- Name: `Droppy`. App Store names are unique; if it's taken, try `Droppy: Dead Zone
  Alerts`. Only the store listing uses this name; the home screen still says Droppy.
- Primary language: English (U.S.)
- Bundle ID: `com.awlevin.droppy`
- SKU: `droppy`
- User access: Full Access

## 3. Create an API key for CI

App Store Connect → Users and Access → Integrations → App Store Connect API → Team
Keys → **+**.

- Name: `Droppy CI`
- Access: **Admin**. Cloud signing needs this to create certificates and profiles.

Download the `.p8` file; Apple only lets you download it once. Note the **Key ID**
shown next to the key and the **Issuer ID** shown above the list.

## 4. Add GitHub secrets

github.com/awlevin/droppy → Settings → Secrets and variables → Actions → **New
repository secret**, four times:

| Secret | Value |
|--------|-------|
| `APPLE_TEAM_ID` | Team ID from step 1 |
| `ASC_KEY_ID` | Key ID from step 3 |
| `ASC_ISSUER_ID` | Issuer ID from step 3 |
| `ASC_KEY_P8` | The whole contents of the `.p8` file, including the BEGIN/END lines |

From a terminal, `gh secret set ASC_KEY_P8 -R awlevin/droppy < AuthKey_XXXXXXXXXX.p8`
does the last one without opening the file.

## 5. Ship a build to TestFlight

Actions → **TestFlight** → Run workflow. It takes about 10 minutes, then Apple
processes the build for another 5 to 15.

In App Store Connect → your app → TestFlight, add yourself to an internal testing group.
Then install the TestFlight app on your iPhone and accept the invite. You won't be asked
about export compliance; the app declares that it uses no non-exempt encryption.

Every later run uploads a new build, numbered by the workflow run.

## 6. Server (for sharing coverage between phones)

The app works without a server: it learns from your own drives and stores everything
on the phone. To share drives and get FCC coverage, deploy `server/`:

1. Create a Neon Postgres database (directly or through the Vercel Marketplace).
2. Create a Vercel project from this repo with **Root Directory** `server`.
3. Set the environment variables `DATABASE_URL` (pooled, with `?sslmode=require`) and
   `CRON_SECRET` (any long random string).
4. Run `DATABASE_URL=... npm run migrate` from `server/`, then deploy.
5. In GitHub → Settings → Secrets and variables → Actions → **Variables**, add
   `DROPPY_SERVER_URL` = the deployment URL, e.g. `https://droppy-xyz.vercel.app`.
   Then run the TestFlight workflow again. To try a server without a new build, set it
   in the app under Settings → Server.

## 7. FCC coverage data

Create a free account at broadbandmap.fcc.gov, then open your profile → Manage API
Access and generate a token. Then, with `DATABASE_URL` pointing at the production
database:

```sh
cd server
FCC_USERNAME=<account email> FCC_HASH_VALUE=<token> \
  npm run ingest:fcc -- --state 08 --bbox 37,-109.05,41,-102.04
```

That's Colorado. Other states use their FIPS code (Utah 49, New Mexico 35, Wyoming 56).
Each state takes a while because the FCC API is rate limited.
