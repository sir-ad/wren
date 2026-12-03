import { existsSync } from "node:fs";
import { join } from "node:path";
import { Button } from "@astryxdesign/core/Button";
import { Heading } from "@astryxdesign/core/Heading";
import { Kbd } from "@astryxdesign/core/Kbd";
import { Link } from "@astryxdesign/core/Link";
import { Text } from "@astryxdesign/core/Text";
import { Install } from "../components/Install";
import { Reactor } from "../components/Reactor";
import styles from "./page.module.css";

const REPO = "https://github.com/sir-ad/wren";
const TRAILER = `${REPO}/releases/download/2026.12.03/wren-trailer.mp4`;
const base = process.env.NEXT_PUBLIC_BASE_PATH ?? "";
const img = (f: string) => `${base}/images/${f}`;
const has = (f: string) => existsSync(join(process.cwd(), "public", "images", f));

const BEATS = [
  {
    step: "Say",
    title: "Hold a key. Ask the way you talk.",
    body: <><Kbd keys="alt" /> &ldquo;Prep me for standup.&rdquo;</>,
  },
  {
    step: "Works",
    title: "Wren works inside the notch.",
    body: (
      <ul className={styles.trace}>
        <li data-done>Checking Jira</li>
        <li data-done>Reading Teams</li>
        <li>Your notes</li>
      </ul>
    ),
  },
  {
    step: "Done",
    title: "The answer lands. You never left your doc.",
    body: <span className={styles.quote}>&ldquo;Leo&rsquo;s waiting on the import numbers. Standup in 7.&rdquo;</span>,
  },
];

const FEATURES = [
  { title: "Answers you can see", body: "Timelines, stats, checklists and tables, drawn in the notch while Wren speaks.", image: "notch-thinking.png", alt: "The notch open while Wren reads your calendar", wide: true },
  { title: "What's waiting on you", body: "A greeting, what needs you now, the next meeting with a Join button, and the last answer.", image: "notch-home.png", alt: "Wren's home in the notch" },
  { title: "Your coding agents at a glance", body: "The notch turns amber when one is waiting on you.", image: "notch-agents.png", alt: "Coding agents working, one waiting for review" },
  { title: "Dictate into any app", body: "Hold fn, speak, let go. Punctuated text lands at your cursor, and “scratch that” works." },
  { title: "Meetings, handled", body: "Notes before, insights during, and a debrief with drafts for you to approve after." },
  { title: "Memory you own", body: "Plain files in ~/.wren. Say “off the record” and it stops listening for memories." },
];

const PRIVACY = [
  { step: "Heard on your Mac", body: "Speech recognition, the wake word and the voice all run on device." },
  { step: "Thinks with your Claude", body: "Wren uses Claude Code on your own sign-in. No new account, no middleman." },
  { step: "Nothing sent without you", body: "It never sends, posts, deletes or pays on its own. You say “go ahead”." },
];

export default function Home() {
  return (
    <div className={styles.page}>
      <header className={styles.nav}>
        <a href={`${base}/`} className={styles.wordmark} aria-label="Wren home">wren</a>
        <nav className={styles.links} aria-label="Sections">
          <a href="#how">How it works</a>
          <a href="#features">Features</a>
          <a href="#privacy">Privacy</a>
          <a href={REPO}>GitHub</a>
        </nav>
        <Button label="Get Wren" variant="primary" size="sm" href="#install" />
      </header>

      <main>
        <section className={styles.hero} id="install">
          <div className={styles.heroCopy}>
            <Heading level={1} type="display-1" weight="normal" textWrap="balance">Just say it.</Heading>
            <Text as="p" type="large" color="secondary" textWrap="pretty">
              Wren is a voice in your Mac&rsquo;s notch. Hold a key, ask out loud, and hear the answer while it&rsquo;s
              drawn right where you&rsquo;re looking.
            </Text>
            <Install />
            <Text as="p" type="supporting" color="secondary">
              macOS 14 or later · Apple silicon recommended · Works with Claude Code · Open source, MIT
            </Text>
          </div>
          <Reactor />
        </section>

        <section className={styles.section} id="how" aria-labelledby="how-title">
          <Heading level={2} weight="normal" textWrap="balance"><span id="how-title">One sentence in. Work done.</span></Heading>
          <ol className={styles.beats}>
            {BEATS.map((b, i) => (
              <li key={b.step} className={styles.panel}>
                <span className={styles.label}>{String(i + 1).padStart(2, "0")} · {b.step}</span>
                <Heading level={3} weight="normal">{b.title}</Heading>
                <div className={styles.beatBody}>{b.body}</div>
              </li>
            ))}
          </ol>
        </section>

        <section className={styles.section} id="features" aria-labelledby="features-title">
          <Heading level={2} weight="normal"><span id="features-title">No window. Just the notch.</span></Heading>
          <div className={styles.bento}>
            {FEATURES.map((f) => (
              <article key={f.title} className={styles.panel} data-wide={f.wide || undefined}>
                {f.image && has(f.image) ? (
                  // eslint-disable-next-line @next/next/no-img-element
                  <img className={styles.shot} src={img(f.image)} alt={f.alt} loading="lazy" />
                ) : null}
                <Heading level={3} weight="normal">{f.title}</Heading>
                <Text as="p" color="secondary">{f.body}</Text>
              </article>
            ))}
          </div>
        </section>

        <section className={styles.section} id="privacy" aria-labelledby="privacy-title">
          <Heading level={2} weight="normal"><span id="privacy-title">Private by default.</span></Heading>
          <ol className={styles.pipeline}>
            {PRIVACY.map((p) => (
              <li key={p.step} className={styles.panel}>
                <span className={styles.label}>{p.step}</span>
                <Text as="p" color="secondary">{p.body}</Text>
              </li>
            ))}
          </ol>
        </section>

        <section className={styles.section} id="trailer" aria-labelledby="trailer-title">
          <Heading level={2} weight="normal"><span id="trailer-title">See it in 85 seconds.</span></Heading>
          <video className={styles.video} controls preload="none" playsInline
            poster={has("trailer.jpg") ? img("trailer.jpg") : undefined}>
            <source src={TRAILER} type="video/mp4" />
            <Link href={TRAILER}>Download the launch trailer</Link>
          </video>
        </section>
      </main>

      <footer className={styles.footer}>
        <span className={styles.wordmark}>wren</span>
        <Text type="supporting" color="secondary">Your work, one key away.</Text>
        <nav className={styles.links} aria-label="Project">
          <a href={REPO}>GitHub</a>
          <a href={`${REPO}/blob/main/docs/GUIDE.md`}>Guide</a>
          <a href={`${REPO}/blob/main/docs/SAFETY.md`}>Safety</a>
          <a href={`${REPO}/blob/main/LICENSE`}>MIT license</a>
        </nav>
      </footer>
    </div>
  );
}
