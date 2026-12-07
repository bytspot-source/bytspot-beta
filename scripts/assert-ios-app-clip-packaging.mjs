import fs from 'node:fs';
import path from 'node:path';

const root = process.cwd();
const files = {
  project: path.join(root, 'ios/App/App.xcodeproj/project.pbxproj'),
  scheme: path.join(root, 'ios/App/App.xcodeproj/xcshareddata/xcschemes/Clip.xcscheme'),
  plist: path.join(root, 'ios/App/Clip/Info.plist'),
  entitlements: path.join(root, 'ios/App/Clip/Clip.entitlements'),
  appEntitlements: path.join(root, 'ios/App/App/App.entitlements'),
  appDelegate: path.join(root, 'ios/App/App/AppDelegate.swift'),
  nativeShell: path.join(root, 'ios/App/App/NativeShellView.swift'),
  clipApp: path.join(root, 'ios/App/Clip/ClipApp.swift'),
  clipContentView: path.join(root, 'ios/App/Clip/ClipContentView.swift'),
  aasa: path.join(root, 'public/.well-known/apple-app-site-association'),
  rootAasa: path.join(root, 'public/apple-app-site-association'),
  headers: path.join(root, 'public/_headers'),
  index: path.join(root, 'index.html'),
  appBoot: path.join(root, 'public/app-boot.js'),
  ghThumbnail: path.join(root, 'public/media/gh-akwaaba-fifa-ghana-thumbnail.png'),
  clipPatchVerifier: path.join(root, 'ios/App/Clip/ClipPatchVerifier.swift'),
};

const read = (label, file) => {
  if (!fs.existsSync(file)) throw new Error(`${label} missing: ${path.relative(root, file)}`);
  return fs.readFileSync(file, 'utf8');
};

const project = read('Xcode project', files.project);
const scheme = read('Clip shared scheme', files.scheme);
const plist = read('Clip Info.plist', files.plist);
const entitlements = read('Clip entitlements', files.entitlements);
const appEntitlements = read('App entitlements', files.appEntitlements);
const appDelegate = read('AppDelegate.swift', files.appDelegate);
const nativeShell = read('NativeShellView.swift', files.nativeShell);
const clipApp = read('ClipApp.swift', files.clipApp);
const clipContentView = read('ClipContentView.swift', files.clipContentView);
const aasa = read('AASA', files.aasa);
const rootAasa = read('Root AASA alias', files.rootAasa);
const headers = read('AASA headers', files.headers);
const index = read('index.html', files.index);
const appBoot = read('app-boot.js', files.appBoot);
const clipPatchVerifier = read('ClipPatchVerifier.swift', files.clipPatchVerifier);
const stripSwiftComments = (source) => source
  .replace(/\/\*[\s\S]*?\*\//g, '')
  .replace(/\/\/.*$/gm, '');
const stripXmlComments = (source) => source.replace(/<!--[\s\S]*?-->/g, '');
const clipContentViewCode = stripSwiftComments(clipContentView);
const plistCode = stripXmlComments(plist);
const plistArray = (key) => {
  const block = plistCode.match(new RegExp(`<key>${key}</key>\\s*<array>([\\s\\S]*?)</array>`));
  if (!block) return null;
  return [...block[1].matchAll(/<string>([^<]+)<\/string>/g)].map((match) => match[1]);
};
const sameStrings = (actual, expected) => Array.isArray(actual) && actual.length === expected.length && actual.every((value, index) => value === expected[index]);
const plistBool = (key, value) => new RegExp(`<key>${key}</key>\\s*<${value ? 'true' : 'false'}/>`, 'm').test(plistCode);
const aasaJson = JSON.parse(aasa);
const rootAasaJson = JSON.parse(rootAasa);
const applinkIDs = new Set((aasaJson.applinks?.details ?? []).flatMap((detail) => detail.appIDs ?? []));
const appclipIDs = new Set(aasaJson.appclips?.apps ?? []);

const checks = [
  ['Clip native target', project.includes('/* Clip */ = {') && project.includes('isa = PBXNativeTarget;')],
  ['Clip App Store product type', project.includes('com.apple.product-type.application.on-demand-install-capable')],
  ['Clip bundle identifier', project.includes('PRODUCT_BUNDLE_IDENTIFIER = com.bytspot.app.Clip;')],
  ['Clip Info.plist build setting', project.includes('INFOPLIST_FILE = Clip/Info.plist;')],
  ['Clip entitlements build setting', project.includes('CODE_SIGN_ENTITLEMENTS = Clip/Clip.entitlements;')],
  ['Clip Swift sources', ['ClipApp.swift in Sources', 'ClipContentView.swift in Sources', 'ClipPatchVerifier.swift in Sources'].every((value) => project.includes(value))],
  ['Host embeds App Clips', project.includes('/* Embed App Clips */') && project.includes('dstSubfolderSpec = 16;')],
  ['Host depends on Clip target', project.includes('PBXTargetDependency') && project.includes('target = A13F010E2C0FF0010000001E /* Clip */;')],
  ['Clip shared scheme', scheme.includes('BlueprintName = "Clip"') && scheme.includes('BuildableName = "Clip.app"')],
  ['Clip Info.plist declares NSAppClip', plist.includes('<key>NSAppClip</key>')],
  ['Clip requests ephemeral notification capability', plistBool('NSAppClipRequestEphemeralUserNotification', true)],
  ['Clip requests location confirmation capability', plistBool('NSAppClipRequestLocationConfirmation', true)],
  ['Clip associated domain entitlement is bytspot.app only', entitlements.includes('appclips:bytspot.app') && !entitlements.includes('appclips:bytspot.com') && !entitlements.includes('appclips:beta.bytspot.com')],
  ['Main App associated domains are applinks-only for bytspot.app', appEntitlements.includes('applinks:bytspot.app') && !appEntitlements.includes('appclips:bytspot.app') && !appEntitlements.includes('applinks:bytspot.com') && !appEntitlements.includes('applinks:beta.bytspot.com')],
  ['Clip Apple Pay merchant entitlement', entitlements.includes('merchant.com.bytspot.app')],
  ['Clip does not request Core NFC entitlement', !entitlements.includes('com.apple.developer.nfc.readersession.formats')],
  ['Clip Info.plist does not request Core NFC usage', !plist.includes('NFCReaderUsageDescription')],
  ['AASA supports exact /patch compatibility path', aasa.includes('"/": "/patch"')],
  ['AASA supports /access full-app handoff path', aasa.includes('"/": "/access/*"')],
  ['AASA supports published Party Pass handoff path', aasa.includes('"/": "/party/*"')],
  ['AASA supports BYT424 serialized patchId query links', aasa.includes('"/": "/BYT424"') && aasa.includes('"patchId": "BYT424-*"')],
  ['Root AASA alias mirrors well-known AASA', JSON.stringify(rootAasaJson) === JSON.stringify(aasaJson)],
  ['AASA headers force application/json for both Apple lookup paths', headers.includes('/.well-known/apple-app-site-association') && headers.includes('/apple-app-site-association') && (headers.match(/Content-Type: application\/json/g) ?? []).length >= 2],
  ['AASA applinks target Main App and appclips target Clip', applinkIDs.has('MK4J6M36S8.com.bytspot.app') && !applinkIDs.has('MK4J6M36S8.com.bytspot.app.Clip') && appclipIDs.has('MK4J6M36S8.com.bytspot.app.Clip')],
  ['App Clip handoff enters Main App applinks domain', clipApp.includes('components.host = "bytspot.app"') && clipApp.includes('URLQueryItem(name: "source", value: "app_clip")')],
  ['Main App launches pure native SwiftUI root', appDelegate.includes('UIHostingController(rootView: NativeScenePhaseRoot(lifecycle: lifecycle, content: BytspotNativeAppRoot()))') && appDelegate.includes('content.environment(\\.scenePhase, lifecycle.phase)') && !appDelegate.includes('CAPBridgeViewController') && !appDelegate.includes('ApplicationDelegateProxy')],
  ['Main App routes incoming URLs through the native pipeline', appDelegate.includes('NativeIncomingURLCenter.publish(url, scanSource: .deepLink)') && appDelegate.includes('NativeIncomingURLCenter.publish(url, scanSource: .universalLink)')],
  ['Native shell resolves legacy hybrid routes natively', nativeShell.includes('openNativeEquivalent(for: route)') && !nativeShell.includes('CAPBridgeViewController')],
  ['Smart App Banner default is the site root, not the retired Platinum catalog', index.includes('app-argument=https://bytspot.app/"') && !index.includes('app-argument=https://bytspot.app/p/app-clip?patchId=BYT424&amp;tier=platinum') && !index.includes('app-argument=https://bytspot.app/patch"')],
  ['Smart App Banner preserves Party Pass app arguments', index.includes('<script src="/app-boot.js"></script>') && appBoot.includes("pathParts[0] === 'party'") && appBoot.includes('canonicalArgument = current.toString()')],
  ['Share metadata is native-only, not Platinum PWA', index.includes('property="og:title" content="Bytspot — Find the spot. Make the plan. Send the link."') && index.includes('property="og:url" content="https://bytspot.app/"') && !index.includes('Bytspot Platinum Access') && !index.includes('rel="manifest"') && !index.includes('apple-mobile-web-app-capable')],
  ['GH Akwaaba FIFA thumbnail PNG exists', fs.existsSync(files.ghThumbnail)],
  ['Clip calls no missing patch or vendor routes', !/patch\.resolve|patch\.verifyTap|vendors\.search\(|"vendors\.search"|vendors\.getByPatch/.test(clipPatchVerifier + clipApp)],
  ['Old demo patch links never open the sample catalog', clipApp.includes('flow = pathParts.isEmpty && patchId == nil ? .awaitingInvocation : .linkNotInUse') && !clipApp.includes('loadContextAndVerify')],
  ['Clip has no sample catalog, vendor list, checkout or success screens', !/struct ClipCatalogView|struct ClipVendorListView|struct ClipCheckoutView|struct ClipSuccessView|struct ClipLocalService|struct ClipVendor:|ClipPaymentSecureController/.test(clipContentView + clipPatchVerifier) && !/case catalog|case checkout\(|case success\(/.test(clipApp)],
  ['Party Pass backdrop poster reports the container size and fits inside it', clipContentViewCode.includes('struct ClipContainedFillImage') && clipContentViewCode.includes('frame(width: proxy.size.width, height: proxy.size.height)') && clipContentViewCode.includes('ClipContainedFillImage(url: poster, contentMode: .fit)') && !clipContentViewCode.includes('.overlay(AsyncImage(url: poster)')],
  ['Party Pass hero cover box is the cover shape clamped to 4:5...3:2 off the container width', clipContentViewCode.includes('static func boxAspectRatio(for size: CGSize) -> CGFloat') && clipContentViewCode.includes('min(max(size.width / size.height, tallestAspectRatio), widestAspectRatio)') && clipContentViewCode.includes('ClipPartyPoster.boxAspectRatio(for: posterLoader.image?.size ?? .zero)') && clipContentViewCode.includes('height: max(0, containerWidth) / ratio')],
  ['Party Pass hero draws the cover whole, pinned to its box', clipContentViewCode.includes('struct ClipPosterBox') && clipContentViewCode.includes('.scaledToFit()') && clipContentViewCode.includes('.frame(width: size.width, height: size.height)') && clipContentViewCode.includes('accessibilityIdentifier("party-pass-hero-cover")')],
  ['Party Pass scroll column is pinned to the viewport width', clipContentViewCode.includes('.frame(width: viewport.size.width, alignment: .leading)')],
  ['Clip iPhone is portrait-only; iPad keeps the App orientation set', sameStrings(plistArray('UISupportedInterfaceOrientations'), ['UIInterfaceOrientationPortrait']) && sameStrings(plistArray('UISupportedInterfaceOrientations~ipad'), ['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationPortraitUpsideDown', 'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight'])],
];

// ITMS-90865: an App Clip's thinned main bundle must stay under Apple's limit (10 MB below iOS 16).
// The Clip shows no app photography, so it carries its own catalog with only its icon and splash.
const clipCatalog = path.join(root, 'ios/App/Clip/ClipAssets.xcassets');
const folderBytes = (dir) => fs.readdirSync(dir, { withFileTypes: true })
  .reduce((sum, entry) => sum + (entry.isDirectory() ? folderBytes(path.join(dir, entry.name)) : fs.statSync(path.join(dir, entry.name)).size), 0);
checks.push(
  ['Clip bundles its own asset catalog, never the App catalog of photos', /\/\* ClipAssets\.xcassets in Resources \*\/ = \{isa = PBXBuildFile/.test(project)
    && (project.match(/\/\* Assets\.xcassets in Resources \*\/ = \{isa = PBXBuildFile/g) ?? []).length === 1],
  ['Clip asset catalog stays under 3 MB', fs.existsSync(clipCatalog) && folderBytes(clipCatalog) < 3 * 1024 * 1024],
);

const failed = checks.filter(([, ok]) => !ok).map(([name]) => name);
if (failed.length) {
  console.error('[ios-app-clip-packaging] FAIL');
  for (const name of failed) console.error(`- ${name}`);
  process.exit(1);
}

console.log(`[ios-app-clip-packaging] PASS (${checks.length} checks)`);