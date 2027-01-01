import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const shell = readFileSync('ios/App/App/NativeShellView.swift', 'utf8');
const detail = readFileSync('ios/App/App/NativePartyInvitationDetail.swift', 'utf8');
const project = readFileSync('ios/App/App.xcodeproj/project.pbxproj', 'utf8');

function section(source: string, from: string, to: string) {
  const start = source.indexOf(from);
  assert.notEqual(start, -1, `Missing section: ${from}`);
  const end = source.indexOf(to, start + from.length);
  assert.notEqual(end, -1, `Missing end: ${to}`);
  return source.slice(start, end);
}

test('Discover party details route to the invitation, never the personal pass', () => {
  const sheet = section(shell, '.sheet(item: $offeringDetail)', 'private var filterSystem');
  assert.match(sheet, /NativePartyInvitationDetail\(partyID: route.partyID, openAuth: openNativeAuth\)/);
  assert.doesNotMatch(sheet, /NativePartyPassPreview|PartyPassClipView|ClipInviteView/);
  assert.match(sheet, /navigationViewStyle\(\.stack\)/);
});

test('Invitation has its own main-app design and no private pass payload or Clip UI', () => {
  for (const heading of ['THE INVITATION', 'At a glance', 'Your host', 'The plan for the night', 'Tables & sessions']) {
    assert.ok(detail.includes(`"${heading}"`));
  }
  assert.doesNotMatch(detail, /ClipInviteView\(|PartyPassClipView\(|NativePartyPassPreview\(|recapBlock\(|CIFilter|personalQR/);
  assert.match(detail, /native-party-invitation-detail/);
  assert.match(detail, /Scheduled by the host/);
  assert.match(detail, /NativePartyCommerceControls\(partyID: party.id, openAuth: openAuth\)/);
  assert.match(detail, /NativePartyLineup\(partyID: party.id\)/);
  assert.match(detail, /session.priceLabel/);
  assert.match(detail, /discloseLocation: !party.isLocationWithheld/);
  assert.match(detail, /if discloseLocation, let venue/);
});

test('Bookings links to the separate Wallet even with an empty arrival ledger', () => {
  const ledger = section(shell, 'private struct NativeArrivalLedgerPanel:', 'private var arrivalSummaryStrip');
  assert.match(ledger, /Button\(action: openAccess\)/);
  assert.ok(ledger.indexOf('native-bookings-open-wallet') < ledger.indexOf('if items.isEmpty'));
  assert.match(shell, /NativeArrivalLedgerPanel\(openAccess: openPanel.map \{ open in \{ open\(\.access\) \} \}\)/);
  assert.match(shell, /\("WALLET", "Wallet", "Passes, points & access"/);
  assert.match(ledger, /Label\("Open Wallet"/);
  assert.doesNotMatch(detail, /Find your pass in Profile/);
});

test('Invitation refresh is account scoped and stale/cancelled results cannot repopulate it', () => {
  assert.match(detail, /\.task\(id: loadKey\)/);
  assert.match(detail, /userID: sessionStore.authenticatedUserID/);
  assert.match(detail, /guard !Task.isCancelled, loadKey == key else/);
  assert.match(detail, /guard generation == self.generation else/);
  assert.match(detail, /\.onDisappear \{ state.invalidate\(\) \}/);
  assert.match(detail, /\.onChange\(of: sessionStore.token\) \{ _ in refresh\(\) \}/);
});

test('Commerce, authoring and performer surfaces are reachable and compiled', () => {
  const wallet = section(shell, 'private struct NativeWalletLedgerPreferenceSections:', 'private struct NativeManualCheckInWalletSection:');
  const bookings = section(shell, 'private struct NativeArrivalLedgerPanel:', 'private var arrivalSummaryStrip');
  assert.match(wallet, /NativePartyWalletSection\(\)/);
  assert.match(bookings, /NativePartyWalletSection\(\)/);
  assert.match(wallet, /NativePerformerInboxEntry\(\)/);
  for (const path of ['NativeHostStudioView', 'NativePartyControlView']) {
    const view = readFileSync(`ios/App/App/${path}.swift`, 'utf8');
    assert.match(view, /NativePartySessionAuthoringView\(partyID:/);
    assert.match(view, /NativePartyLineupHostSheet\(partyID:/);
  }
  for (const name of ['NativePartyCommerce', 'NativePartyLineup', 'NativePartySessionAuthoring']) {
    assert.equal(project.split(`${name}.swift in Sources`).length - 1, 2);
    assert.equal(project.split(`${name}Tests.swift in Sources`).length - 1, 2);
  }
  const commerce = readFileSync('ios/App/App/NativePartyCommerce.swift', 'utf8');
  assert.match(commerce, /NativePartyPersonalPassView\(partyID:/);
  assert.match(commerce, /events.pass.attendeeCredential/);
  assert.match(commerce, /NativePartyLineup\(partyID: partyID\)/);
  const authoring = readFileSync('ios/App/App/NativePartySessionAuthoring.swift', 'utf8');
  assert.match(authoring, /events.sessionAuthoring.access/);
  assert.doesNotMatch(authoring, /events.sessions.access/);
});

test('Performer review and removal buttons opt out of List row-wide automatic activation', () => {
  const lineup = readFileSync('ios/App/App/NativePartyLineup.swift', 'utf8');
  const privateContent = section(lineup, '@ViewBuilder private var privateContent:', 'private var retryBlock:');
  for (const action of ['editEntry', 'removal']) {
    assert.match(privateContent, new RegExp(String.raw`\{ ${action} = entry \}\s*\.buttonStyle\(\.borderless\)`),
      `${action} must remain independently tappable inside its List row`);
  }
});

test('Nearby invitations survive Home and catalog gaps without becoming personal passes or Plan inventory', () => {
  const home = section(shell, 'static func trustedHomeCards(', 'static func venueRailVenues(');
  assert.match(home, /snapshot\.trustworthyNearbyPartyCards/);
  const homeSheet = section(shell, '.sheet(item: $homePartyInvitation)', '.sheet(isPresented: $showValetRideSheet)');
  assert.match(homeSheet, /NativePartyInvitationDetail\(partyID: party.partyID/);
  const nearbySheet = section(shell, '.sheet(item: $nearbyInvitationDetail)', '.sheet(item: $detailVenue)');
  assert.match(nearbySheet, /NativePartyInvitationDetail\(partyID: party.partyID/);
  assert.doesNotMatch(nearbySheet, /NativePartyPassPreview|NativePartyPersonalPassView/);
  assert.match(shell, /nearbyInvitations\(in: regionalSnapshot, catalog: catalogRows\)/);
  assert.match(shell, /guard card.nearbyParty == nil else \{ return \}/);
});

test('Clip waits for invocation and renders a recoverable party error instead of silently showing vendors', () => {
  const model = readFileSync('ios/App/Clip/ClipApp.swift', 'utf8');
  const view = readFileSync('ios/App/Clip/ClipContentView.swift', 'utf8');
  assert.match(model, /@Published var flow: ClipFlowStep = \.awaitingInvocation/);
  assert.match(view, /case \.awaitingInvocation:/);
  assert.match(view, /invocation\.retryPartyInvite\(\)/);
  assert.match(view, /PartyPassClipView\(invite: invite, showOverlay: \$showOverlay\)\s*\.id\(invite.id\)/);
  const load = section(model, 'private func loadPartyInvite(', 'private static func patchId(');
  assert.match(load, /if generation == invocationGeneration/);
  assert.match(load, /guard !Task.isCancelled, generation == invocationGeneration else/);
  assert.match(load, /guard invite.id == partyID else/);
});

test('The new screen is registered in the main app build, not copied into the Clip', () => {
  assert.equal(project.match(/NativePartyInvitationDetail.swift in Sources/g)?.length, 2);
  assert.equal(project.match(/path = NativePartyInvitationDetail.swift/g)?.length, 1);
  assert.equal(project.match(/D92400022026092400000001 \/\* NativePartyInvitationDetail.swift \*\//g)?.length, 3);
});

test('The recap leads to hosting and planning, presented from the pass so an album reload cannot close them', () => {
  const pass = section(shell, 'struct NativePartyPassPreview: View', '@ViewBuilder private func partyCard');
  assert.match(pass, /fullScreenCover\(isPresented: \$hostingNext, onDismiss: \{ Task \{ await loadRecap\(\) \} \}\)/);
  assert.match(pass, /NativeHostStudioView\(circles: hostCircles/);
  assert.match(pass, /sheet\(item: \$nextPlanDraft/);
  assert.match(pass, /NativePlanDetailSheet\(planID: plan\.id/);
  const recap = section(shell, '@ViewBuilder private func recapBlock', '@MainActor private func loadHostCircles');
  assert.ok(recap.includes('recapNextSteps'));
  for (const title of ['Host your own', 'Plan the next one']) assert.ok(recap.includes(`title: "${title}"`));
  assert.doesNotMatch(recap, /\.sheet\(|\.fullScreenCover\(/);
});
