// The privacy policy, the terms of use and the "page not found" page.

import { analyticsEnabled, email, jurisdiction, publisher } from "../site";
import { signupOrigin } from "../release";

const operator = publisher || "the RideSync team";

function Policy({ title, effective = "14 December 2026", children }) {
  return (
    <article className="container document">
      <h1>{title}</h1>
      <p className="effective">Effective {effective}</p>
      {children}
      <h2>Contact RideSync</h2>
      <p>For questions or privacy requests, email <a href={"mailto:" + email}>{email}</a>. Please leave private invitations and music files out of your message.</p>
    </article>
  );
}

export function Privacy() {
  return (
    <Policy title="Privacy policy" effective="24 December 2026">
      <p>This policy explains what information the RideSync website and Android app handle and why. RideSync is run by {operator}{publisher ? ", the controller of the personal data described here" : ""}. You don’t need an account. RideSync doesn’t record your voice. It uses GPS only when you record a solo ride or share your location.</p>

      <h2>On your phone</h2>
      <p>The app stores copies of imported tracks, file details and a local music library. It keeps your selected ride server address and device keys in secure storage. Remove tracks from your library or clear the app’s storage to remove local data. Copies already sent to a friend stay on their device.</p>

      <h2>Solo rides and location</h2>
      <p>When you tap Record this ride, the app uses GPS, including while the screen is locked, until you finish recording. The route, times and speeds stay in the app’s storage on your phone. We never receive them. Delete a ride from Ride history or clear the app’s storage to remove it. Android cloud backup leaves rides out. An iPhone backup can include them.</p>
      <p>Your location or route leaves the app only when you share it, or when you open a destination or parking spot in a maps app. The app you choose then handles it under its own policy.</p>

      <h2>Nearby devices and camera</h2>
      <p>Bluetooth and nearby Wi-Fi permissions let phones find each other, coordinate playback and share selected files. Some Android versions also ask for location access to discover nearby devices. Nearby rides don’t use it to track where you are. The camera scans ride codes. You can enter an invite manually instead. On Android, <a href="https://developers.google.com/ml-kit/terms">Google ML Kit</a> processes scans on the device and sends usage and performance metrics to Google.</p>
      <p>When a rider accepts a file offer, the host’s phone sends that music directly to the receiving phone. Google Play services may collect device and connection diagnostics for Nearby transfers. See <a href="https://developers.google.com/nearby/connections/overview#data_collection">Google’s Nearby data collection details</a> and your Android usage and diagnostics settings.</p>

      <h2>What the group shares</h2>
      <p>Riders exchange identifiers, readiness, queue details, playback commands and timing. Song titles may include filenames. Keep invitations private because anyone with a copy may be able to join.</p>
      <p>Online rides send those details, file sizes, durations, file fingerprints and invitation or reconnect credentials to the ride server chosen by your group. That server can see your network address. Music files are never sent to it. Connections on a local network can be unencrypted, so use a trusted network.</p>

      <h2>How long ride details last</h2>
      <p>The standard RideSync ride server holds rides in memory only. Invites stop accepting new riders after an hour. Rides expire after 12 hours at most, after two minutes with everyone offline or when the server restarts. The app keeps reconnect credentials for up to 13 hours. Whoever runs your group’s server may keep separate network logs, so ask your organizer.</p>

      <h2>Website and sharing</h2>
      <p>Your browser creates invitation QR images on your device. The website doesn’t upload your invite. When you save or send a QR, the recipient or sharing app can read it. The app’s Share app option makes the installer available on your local network for up to 10 minutes.</p>
      <p>Web hosting providers receive network addresses and request details to deliver pages and may keep access logs. This site sets no cookies.</p>
      {analyticsEnabled
        ? <p>We use <a href="https://plausible.io/data-policy">Plausible</a> on the home page to count visits, download clicks, demo plays and beta signups. It processes network addresses and browser details only to produce daily counts. We leave out query strings, referrers and invitations.</p>
        : <p>Website analytics are off. We don’t send page views or clicks to an analytics provider.</p>}

      <h2>Beta signup</h2>
      <p>If you join the beta, we use your email address only to send your invitation and important beta updates, because you asked us to. {signupOrigin
        ? <>Signups are collected through our form provider at {new URL(signupOrigin).hostname}, which stores the address on our behalf.</>
        : <>If you email us to join, we keep your message in our mailbox.</>} We delete your address when the beta ends or when you ask, whichever comes first. We never sell it.</p>

      <h2>Why we use this information</h2>
      <p>We handle ride and device details only to provide the features you choose to use, such as finding nearby riders, keeping playback in time and sending a song you accept. We use beta signup emails because you asked to hear from us. We don’t sell personal information or use it for advertising.</p>

      <h2>Your rights</h2>
      <p>Depending on where you live, you may have the right to access, correct or delete personal information we hold about you, to object to or restrict how it’s used, to withdraw consent and to receive a copy of it. Most RideSync data stays on your own phone, where you can delete it yourself. For anything we hold, such as a beta signup, email us and we’ll respond within 30 days. You can also complain to your local data protection authority.</p>

      <h2>Children</h2>
      <p>RideSync isn’t intended for children under 13, or under the minimum age required in your country. We don’t knowingly collect information from them. If you believe a child has given us their details, contact us and we’ll delete them.</p>

      <h2>Changes to this policy</h2>
      <p>We’ll update this page and its effective date when our practices change. If a change is significant and we have your email from the beta, we’ll tell you before it takes effect.</p>
    </Policy>
  );
}

export function Terms() {
  return (
    <Policy title="Terms of use">
      <p>These terms are an agreement between you and {operator} for using the RideSync website, app and ride server software. By using RideSync, you agree to them. If you don’t agree, please don’t use RideSync.</p>

      <h2>Beta software</h2>
      <p>RideSync is in beta. Features may change or be removed, connections can drop and playback timing varies across devices. Don’t rely on RideSync for navigation, emergencies or safety communications.</p>

      <h2>Ride safely</h2>
      <p>Set up your music and invitations while parked. Follow local laws on earphones and phone use while riding. Keep the volume low enough to hear traffic, and stop somewhere safe before adjusting your phone. You are responsible for riding safely.</p>

      <h2>Music and invitations</h2>
      <p>You are responsible for the music you import or send. Only use and share recordings you have the right to share. Buying a song or subscribing to a service may not give you permission to distribute it. Share ride codes only with your group and respect other riders’ privacy.</p>

      <h2>Acceptable use</h2>
      <p>Don’t join a ride without permission, interfere with other groups, bypass access controls or send harmful or misleading files. Only install RideSync from the official website or another source you trust.</p>

      <h2>Ownership</h2>
      <p>The RideSync name, logo, app and website belong to {operator}. The songs included with RideSync are provided for listening inside the app. You keep all rights to your own music.</p>

      <h2>Ending your use</h2>
      <p>You can stop using RideSync at any time by uninstalling the app. We may pause or end the beta, or your access to it, at any time, for example to fix a problem or protect other riders.</p>

      <h2>No warranty</h2>
      <p>RideSync is provided “as is” and “as available”, without warranties of any kind, to the extent permitted by law.</p>

      <h2>Limitation of liability</h2>
      <p>To the extent permitted by law, {operator} is not liable for indirect, incidental or consequential losses, lost data or harm arising from riding while using RideSync. Nothing in these terms limits liability that cannot legally be limited, such as for death or personal injury caused by negligence, or your statutory rights as a consumer.</p>

      <h2>Changes to these terms</h2>
      <p>We may update these terms as RideSync develops. We’ll change the effective date above and announce significant changes on this website. Continuing to use RideSync after a change means you accept the updated terms.</p>

      {jurisdiction && <>
        <h2>Governing law</h2>
        <p>These terms are governed by the laws of {jurisdiction}, without affecting any mandatory consumer protections in the country where you live.</p>
      </>}
    </Policy>
  );
}

export function NotFound() {
  return (
    <section className="container document">
      <p className="effective">Error 404</p>
      <h1>Page not found</h1>
      <p>The link may have changed or the page may have moved.</p>
      <a href="/" className="button button-primary">Back to RideSync</a>
    </section>
  );
}
