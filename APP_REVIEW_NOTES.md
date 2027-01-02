# Bytspot — App Review Notes

Copy/paste these notes into App Store Connect for the current submission build.
Demo account passwords belong in the App Store Connect sign-in fields, not in
this file or the repository.

## Demo Accounts

Two accounts are provided, because one of the reviewable flows deletes the
account it is testing.

| Account | Use |
| --- | --- |
| `appreview+1@bytspot.com` | General review — everything except account deletion |
| `appreview+2@bytspot.com` | Account deletion and restoration |

Deleting an account starts a 30-day grace period during which the address stays
reserved, so `appreview+2` cannot be signed up again immediately after the test.
Signing back in with the same credentials during the grace period cancels the
deletion and returns the account to normal — the app states this on screen when
it happens. Please use `appreview+1` for any review that follows the deletion
test.

## Review Notes

Thank you for reviewing Bytspot.

- Bytspot is an invitation and access app for parties and venues. A host
  publishes a Party, shares a link, and guests hold a pass to get in.
- **Signing in with the demo accounts:** on the first screen, tap **Other ways to
  sign in**, then **Continue with email**. **Look around** opens the app without
  an account.
- The main reviewable flows for this build are:
  - **Party Pass** — open a party invitation, RSVP, and view the resulting pass.
    After a confirmed RSVP the pass opens with its door QR and Apple's **Add to
    Apple Wallet** button; the Wallet pass carries the same single-use code.
    After the Party ends and its host publishes a recap, admitted guests see its
    photos on the pass, with **Host your own** and **Plan the next one** below
  - **Plan Budget and trip dates** — in **Start Plan → Details**, or **Edit** on a
    saved Plan, set a start and end date, a group size and a budget. Costs are the
    member's own estimates plus any Bytspot offers they accepted
  - **Find a flight** — while signed in, open **Discover → Move** and tap **Find
    a flight**, choose the cities and dates, then **Check live fares**. This
    opens Aviasales in the browser. Back in the app, **Start a Plan for this
    trip** fills in a Plan. It is also in a Plan with **Flight** among its needs,
    and on Home at some times of day
  - **Add your flight** — in a saved Plan, type a flight number and choose the
    departure date. Times and delays come from FlightAware. Use a real upcoming
    flight; the app does not ask for the airline's confirmation code
  - **Takeout** — open a restaurant or coffee place. **Call to order** calls it,
    and **Order online**, where there is a link, opens its ordering page outside
    the app. The drive time shows only when location is allowed. Back in the
    app, the guest can answer **Did you order?** and tap **I'm heading out**,
    which opens directions. If the restaurant has a Bytspot business that can
    receive messages, a signed-in guest can instead send it the name on the
    order and their drive time, once. Their location is never sent
  - **Concierge events** — in **Concierge**, type "events near me this weekend"
    or "something fun for kids". Event cards link to Ticketmaster in the browser,
    or open a Bytspot party in the app
  - **Concierge budget** — in **Concierge**, type "Plan dinner and drinks for 2
    with $150 total". A budget card shows estimated costs where
    prices are known. The budget is added to a Plan only if the member turns on **Include budget in Plan**
  - **Motion Cover** — in **Host Studio**, choose a 5–15 second video as the
    Party's cover instead of a photo. It plays silently until a guest turns on
    sound
  - **Ride and Car pickup** — in a Plan, **Add a stop → Ride** or **Car pickup**
  - **Host bands** — in **Party Control → Bands & fobs**, a host sets up Bytspot
    NFC bands assigned to their account, then links one to a guest at the door
    and taps it to check them in. Needs an iPhone with NFC and physical bands, so
    it may not be reviewable without them; the QR pass remains the main door flow
  - **Events on Home and Discover** — tap an event card for its date, venue and
    price. **Get tickets** opens Ticketmaster in the browser
  - **Bytspot for business** — in **Profile**, a host with a Bytspot business
    signs in with a code sent to the business's email. They write a welcome page
    for guests, make a Wi-Fi code and a page code to print, and set up NFC tags
    Bytspot assigned to them. The Wi-Fi password is used only on the device to
    draw the code; it is not sent or stored. Needs a business account Bytspot
    has approved, so it may not be reviewable with the demo accounts
  - **Host Studio** — create and publish a Party, then share its link
  - **Party Control** — the host's view of their guest list, admissions,
    share-link expiry, and where their ticket money is. The **Payouts** line is
    information only: it is not a balance, and nothing can be spent or withdrawn
  - **Network** — find contacts already on Bytspot (requires Contacts access).
    **Invite friends** shares a link that earns points when a friend joins
  - **Feedback** — after a Party or Plan ends, guests can rate it (1–5 stars,
    optional tags and note) from a Home card or the notification; hosts see only
    the average and count
  - **Account deletion and restoration** — Profile → Safety & Legal
  - Home, Discover, Map, and Concierge browsing
- Profile is opened from the Home screen (avatar/profile entry), not from the
  tab bar. A guest sees **Sign In** at the bottom of Profile; a signed-in
  member sees **Log Out**.

## Account Deletion — Guideline 5.1.1(v)

- In-app deletion is at **Profile → Safety & Legal → Delete Account**.
- Confirming deletion signs the member out immediately and revokes the session.
- Deletion is soft for a fixed 30-day grace period, then the record is purged
  irreversibly. Identity hashes used for contact discovery are removed at the
  point of request rather than at purge.
- Signing in again within the grace period cancels the deletion, and the app
  reports the restoration rather than restoring silently.

## Permissions

- **Notifications** — the full app never requests notification authorization at
  launch. It asks only when the member turns alerts on in notification settings,
  or after they add something to a Plan, RSVP, or get a ticket, when an in-app
  card offers "Get a reminder before it starts?". The system prompt appears only
  if they tap Allow; "Not now" is not shown again for 7 days. Alerts cover party
  activity (a guest RSVP reaching a host, a host's decision reaching that guest,
  and arrival at the door), reminders before a Party or Plan starts, additions
  to a shared Plan, and a request to rate a Party or Plan after it ends. The App Clip may request ephemeral authorization for invite
  follow-up during the Clip session, as declared in the App Clip plist.
- **Location** — optional. The app can be reviewed without granting it; without
  a location fix the Map opens on the last known area, or Midtown Atlanta,
  instead of a world view. The app does **not** use background location.
- **Contacts** — optional, and only requested from the Network screen. Contact
  discovery matches on salted hashes; raw contact details are not stored.

## Review-Build Notes

- The iOS App target is pure native SwiftUI. It does not launch, embed, or
  package a Capacitor/React webview, web bundle, Cordova config, or Capacitor
  SwiftPM bridge.
- The repository root still contains Capacitor npm packages for the separate
  React web beta only. Those packages are not linked into the iOS App target or
  bundled in the App Store submission.
- Occupancy and availability shown for venues is labelled by source. Anything
  described as typical is a historical pattern, not a live reading, and the app
  does not present the two as the same thing.
- Paid Party tickets are admission to real-world, in-person events
  (Guideline 3.1.3(e) / 3.1.5(a)). They are paid through Stripe Checkout on
  `checkout.stripe.com`: the full app opens it in Safari, and the App Clip in
  a Safari view. A pass is granted only after the server confirms payment.
  Paid venue offers on a Plan use the same Stripe Checkout. No digital content
  or subscriptions are sold, so In-App Purchase is not used.
- **Plan Budget** is a calculator. It does not hold, move or lend money, and it
  shows no live prices from airlines, hotels or car companies.
- **Concierge budget** amounts are estimates from prices listed by Bytspot
  businesses and hosts, and from Google's price ranges. A stop with no known
  price says so. Tax, tip and travel amounts are labelled as allowances.
- **Find a flight** sells nothing in the app. It may show a recently seen fare,
  labelled as recent and not as the price of the trip. Live fares and booking
  are on Aviasales and the airline or agency it links to, in the browser. The
  screen labels it a paid link. Flights are real-world
  travel (Guideline 3.1.3(e)), so In-App Purchase is not used.
- **Takeout** is ordered from and paid to the restaurant, for real-world food
  (Guideline 3.1.3(e)). Bytspot takes no order or payment for it.
- **Concierge events** come from Ticketmaster, Bytspot hosts and the Bytspot team.
  Tickets are for real-world, in-person events and are bought on Ticketmaster in
  the browser, not in the app (Guideline 3.1.3(e)).
- **Host payouts:** **Set up payouts** in Bytspot for business opens Stripe in
  the browser. It is for real-world services (Guideline 3.1.3(e)), and the
  welcome page is free and works without it.
- **Invite points** are earned when an invited friend joins and confirms their
  email. Points have no cash value, are not sold, and can't be spent in
  the app.
- **Not visible at submission:** two sections stay hidden until the Bytspot team
  posts something, and nothing is posted yet. **Tonight promos** (Home and Map)
  show what's on at bars and restaurants, with links to RSVP, tickets or a table.
  **Taste of home** (Home, Discover and search) lists local food sellers to call;
  guests pay the seller in person. Both are for real-world events and goods
  (Guideline 3.1.3(e)), and Bytspot takes no payment in either.
- **Ride and Car pickup** only open Uber or Lyft (with the drop-off filled in),
  or Turo, Zipcar, Enterprise, Hertz or Avis, in their own app or website.
  Bytspot books, quotes and charges nothing for them. The Plan lists the ride
  or car as Not booked; the member can mark it booked themselves, and the app
  labels that as their own report.

## Suggested Quick Path

1. Open the app, tap **Other ways to sign in → Continue with email**, and sign
   in with `appreview+1@bytspot.com`
2. From **Home**, open **Host Studio** and publish a Party, then share its link
3. Open that link to see the Party Pass and RSVP flow, then tap **Add to Apple
   Wallet**
4. Open **Party Control** to review the guest list, admissions, and share-link
   expiry
5. Start a Plan and set dates, group size and **Plan Budget** under **Details**,
   then **Add a stop → Ride** to open the Get a ride sheet, or
   **Car pickup** to choose a car provider
6. Review **Home**, **Discover**, **Map**, and **Concierge**
7. From **Home**, open **Profile** for account settings and legal links
8. Sign out, sign in with `appreview+2@bytspot.com`, and test **Delete
   Account**; sign in again with the same credentials to see the restoration

## App Clip

- The App Clip is invoked from Bytspot party invitation links hosted at
  `https://bytspot.app/party/…` (registered App Clip experience).
- It presents the invitation, with the host's cover when one is published, and
  RSVP in a single screen; joining does not require the full app. Paid tiers
  open Stripe Checkout as described above.
- It may request ephemeral notification authorization so invite follow-up can be
  shown during the App Clip session.
- A "Get the full app" handoff opens the App Store product page; state is shared
  with the full app via an App Group.
- Share links expire when the party ends. An expired link is indistinguishable
  from a party that never existed, by design. Guests who already hold a pass
  keep it after expiry.

## Support

- Support URL: https://bytspot.app/support
- Privacy Policy: https://bytspot.app/privacy
- Terms: https://bytspot.app/terms
- Disclaimer: https://bytspot.app/disclaimer
