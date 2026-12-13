import React from 'react';
import { Link } from 'react-router-dom';
import { useAuth } from '../hooks/useAuth';
import LookThroughFlowChart from '../components/portfolio/LookThroughFlowChart';
import demoFlow from '../components/landing/demoFlow';
import logoDarkBlue from '../assets/logos/logo-darkblue-nobg.png';
import shotExposure from '../assets/landing/exposure.webp';
import shotSimilarity from '../assets/landing/similarity.webp';
import shotRiskDrivers from '../assets/landing/risk-drivers.webp';
import './landing.css';

// Public landing page (signed-out visitors and demo visitors at /). Every
// figure and screen is the public demo portfolio's, so all of it can be
// checked by clicking through /demo.

// A screen of the app in a quiet browser window, with a line on what to read in it.
const Frame: React.FC<{ tab: string; caption?: React.ReactNode; className?: string; children: React.ReactNode }> = ({
  tab, caption, className, children,
}) => (
  <figure className={`lp-figure${className ? ` ${className}` : ''}`}>
    <div className="lp-frame">
      <div className="lp-frame-bar">
        <span className="lp-dots" aria-hidden="true"><i /><i /><i /></span>
        <span className="lp-frame-tab">{tab}</span>
      </div>
      <div className="lp-frame-body">{children}</div>
    </div>
    {caption && <figcaption>{caption}</figcaption>}
  </figure>
);

// The demo's recorded answer to "What if I sell Apple and buy a world ETF?",
// set as HTML so it stays sharp and aligned at every width.
const SCENARIO_ROWS: { label: string; before: string; after: string; change: string }[] = [
  { label: 'Apple, looked through', before: '14.7%', after: '7.2%', change: '−7.5 pts' },
  { label: 'Technology', before: '52.8%', after: '47.3%', change: '−5.5 pts' },
  { label: 'United States', before: '83.7%', after: '81.5%', change: '−2.2 pts' },
  { label: 'Top 5 holdings', before: '45.1%', after: '38.8%', change: '−6.3 pts' },
  { label: 'Effective number of holdings', before: '19.2', after: '26.2', change: '+7.0' },
];

const AskPreview: React.FC = () => (
  <div className="lp-chat">
    <div className="lp-chat-q">What if I sell Apple and buy a world ETF?</div>
    <div className="lp-chat-tool">Ran a what-if on your portfolio</div>
    <div className="lp-chat-card">
      <div className="lp-chat-card-head">
        <span>Scenario result</span>
        <span className="lp-num">€80,514 → €79,965</span>
      </div>
      <table className="lp-chat-table">
        <thead>
          <tr><th scope="col">Share of portfolio</th><th scope="col">Before</th><th scope="col">After</th><th scope="col" className="lp-chat-change">Change</th></tr>
        </thead>
        <tbody>
          {SCENARIO_ROWS.map((r) => (
            <tr key={r.label}>
              <th scope="row">{r.label}</th>
              <td>{r.before}</td>
              <td className="lp-chat-after">{r.after}</td>
              <td className="lp-chat-change">{r.change}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
    <div className="lp-chat-a">
      <p>Sold all 20.7 Apple shares (€6,411) into the iShares Core MSCI World (EUNL), the world ETF you already hold.</p>
      <ul>
        <li><strong>Apple 14.7% → 7.2%:</strong> you don’t exit Apple. EUNL still holds it, so the single-stock bet is gone but the index weight stays.</li>
        <li><strong>Tech 52.8% → 47.3%:</strong> more diversified, but still tech-heavy because QDVE and EXXT are untouched.</li>
        <li><strong>Concentration eases:</strong> the top 5 fall from 45.1% to 38.8%; EUNL becomes 55.3% of the portfolio.</li>
      </ul>
      <p className="lp-chat-note">The €548 drop is share rounding on the reinvestment; the trade itself is value-neutral.</p>
    </div>
  </div>
);

// A sequence, so it is numbered.
const STEPS: { title: string; body: string }[] = [
  {
    title: 'Add what you own',
    body: 'Find your ETFs by name, ticker or ISIN (over 700 iShares funds) and add single stocks next to them. The number of shares is all it needs; add a purchase price to track your gains.',
  },
  {
    title: 'Aumora opens every fund',
    body: 'It reads each fund’s published holdings, refreshed weekly, and adds them to your direct stocks, so every company counts once, at its real weight.',
  },
  {
    title: 'Read it, then ask',
    body: 'Exposure, overlap, risk and performance are worked out for you. Anything the screens don’t answer, you can ask in plain language.',
  },
];

const ALSO: { title: string; body: string }[] = [
  { title: 'Performance against a benchmark', body: 'Portfolio value against the S&P 500, MSCI World, Nasdaq or DAX, with your return split by holding and into price, dividends and currency.' },
  { title: 'Risk in detail', body: 'Volatility, beta, Sharpe ratio, drawdowns and value at risk, plus where you sit against the efficient frontier.' },
  { title: 'Correlation', body: 'How your positions move together, with near-duplicates flagged and the best diversifiers named.' },
  { title: 'Valuation', body: 'Blended P/E, P/B and dividend yield of every company underneath your funds.' },
  { title: 'Compare', body: 'Put funds and stocks side by side, down to the companies’ revenue and margins.' },
  { title: 'Privacy mode and your currency', body: 'Hide every amount and keep the percentages; show everything in euros, dollars, pounds, francs and six more.' },
];

const DEMO_QUESTIONS = [
  'What is my biggest exposure?',
  'How would a 15% tech drop hit me?',
  'Could I reach €1M by 2045 saving €1,000/mo?',
  'What’s inside my largest ETF?',
];

const Landing: React.FC = () => {
  // A demo visitor who comes back here keeps their session: /demo resumes it.
  const { isGuest } = useAuth();
  const demoCta = isGuest ? 'Back to the demo' : 'Explore the demo portfolio';

  return (
    <div className="lp">
      <header className="lp-nav">
        <div className="lp-wrap lp-nav-inner">
          <Link to="/" aria-label="Aumora home"><img src={logoDarkBlue} alt="Aumora" height={26} /></Link>
          <nav className="lp-nav-links">
            <a href="#how" className="lp-navlink lp-hide-sm">How it works</a>
            <Link to="/login" className="lp-navlink">Sign in</Link>
            <Link to="/demo" className="lp-btn lp-btn-sm">{isGuest ? 'Back to the demo' : 'Try the demo'}</Link>
          </nav>
        </div>
      </header>

      <main>
        <section className="lp-wrap lp-hero">
          <h1>See what your actual holdings are.</h1>
          <p className="lp-lede">
            Aumora opens every fund in your portfolio down to the companies inside, then shows your real exposure,
            what drives your risk and where your wealth could go. And you can ask about any of it.
          </p>
          <div className="lp-ctas">
            <Link to="/demo" className="lp-btn">{demoCta}</Link>
            <Link to="/register" className="lp-btn lp-btn-ghost">Create a free account</Link>
          </div>

          <Frame
            tab="Demo portfolio / Exposure"
            className="lp-hero-frame"
            caption="Each position opened up to the companies inside. Point at a company to see which positions hold it."
          >
            <div className="lp-app-card">
              <div className="lp-app-card-title">Where your money actually goes</div>
              <LookThroughFlowChart data={demoFlow} animate height={400} />
            </div>
          </Frame>
        </section>

        <section className="lp-wrap lp-facts" aria-label="What a broker statement doesn’t show">
          <div className="lp-fact">
            <div className="lp-fact-head">The same stock, counted twice</div>
            <p>A company you hold directly usually sits inside your ETFs too. Aumora adds it up to your real weight.</p>
          </div>
          <div className="lp-fact">
            <div className="lp-fact-head">Two funds, one bet</div>
            <p>ETFs with different names can hold mostly the same companies. Aumora shows how much they overlap.</p>
          </div>
          <div className="lp-fact">
            <div className="lp-fact-head">Size isn’t risk</div>
            <p>A small position can carry an outsized share of your risk. Aumora shows which ones do.</p>
          </div>
        </section>

        <section id="how" className="lp-wrap lp-how">
          <h2>How it works</h2>
          <ol className="lp-steps">
            {STEPS.map((s) => (
              <li key={s.title}>
                <h3>{s.title}</h3>
                <p>{s.body}</p>
              </li>
            ))}
          </ol>
        </section>

        <section className="lp-wrap lp-features" aria-label="Features">
          <article className="lp-feature lp-feature-wide">
            <div className="lp-feature-copy">
              <span className="lp-pill lp-pill-quiet">Exposure</span>
              <h3>Every company once, with where it comes from</h3>
              <p>
                Your stocks and the inside of every fund in one list. For each company you see the total, how much you hold
                directly and how much arrives through your ETFs, so a stock you also own through three funds stops hiding.
              </p>
            </div>
            <Frame
              tab="Demo portfolio / Exposure"
              caption="Apple is 14.7% of the demo portfolio: €6,411 held directly and €5,390 more through its ETFs."
            >
              <img src={shotExposure} alt="Top security exposures: Apple, NVIDIA, Microsoft, Amazon and Broadcom with direct and via-ETF values" loading="lazy" decoding="async" />
            </Frame>
          </article>

          <article className="lp-feature lp-feature-wide">
            <div className="lp-feature-copy">
              <span className="lp-pill lp-pill-quiet">Overlap</span>
              <h3>Funds that look different but hold the same</h3>
              <p>
                Every pair of your ETFs scored by how much they share, and the exact holdings behind the number. Two funds
                with different names can be one bet in practice.
              </p>
            </div>
            <Frame
              tab="Demo portfolio / ETFs"
              caption="The MSCI World (EUNL) and MSCI ACWI (IUSQ) funds share 90 holdings and overlap 89%."
            >
              <img className="lp-shot-xwide" src={shotSimilarity} alt="ETF overlap matrix with EUNL and IUSQ at 89%, and the holdings they share" loading="lazy" decoding="async" />
            </Frame>
          </article>

          <article className="lp-feature">
            <div className="lp-feature-copy">
              <span className="lp-pill lp-pill-quiet">Risk</span>
              <h3>What actually drives your risk</h3>
              <p>
                Each position’s share of the portfolio’s risk next to its share of the money. A volatile stock can carry
                twice its weight in risk; a broad fund usually carries less.
              </p>
            </div>
            <Frame
              tab="Demo portfolio / Analytics"
              caption="NVIDIA carries 14% of the risk at 2.1× its weight; the MSCI World fund carries 37%, less than its 48% weight."
            >
              <img src={shotRiskDrivers} alt="What’s driving your risk: each position’s share of risk compared with its weight" loading="lazy" decoding="async" />
            </Frame>
          </article>

          <article className="lp-feature">
            <div className="lp-feature-copy">
              <span className="lp-pill lp-pill-quiet">Ask</span>
              <h3>Ask about your portfolio, get your numbers back</h3>
              <p>
                Ask what a trade would change, how a market drop would hit you, or whether you’ll reach a goal. Aumora runs
                the calculation on your actual positions before it answers, and changes nothing unless you accept.
              </p>
              <div className="lp-try">
                <div className="lp-try-label">Try these in the demo</div>
                <div className="lp-chips">
                  {DEMO_QUESTIONS.map((q) => (
                    <Link key={q} to="/demo?tab=chat" className="lp-chip">{q}</Link>
                  ))}
                </div>
              </div>
            </div>
            <Frame tab="Demo portfolio / Ask" caption="A recorded answer from the demo, shortened.">
              <AskPreview />
            </Frame>
          </article>
        </section>

        <section className="lp-wrap lp-also">
          <h2>Also in the app</h2>
          <dl className="lp-also-grid">
            {ALSO.map((a) => (
              <div key={a.title}>
                <dt>{a.title}</dt>
                <dd>{a.body}</dd>
              </div>
            ))}
          </dl>
        </section>

        <section className="lp-wrap">
          <div className="lp-principle">
            <div>
              <h2>Clarity, not advice.</h2>
              <p>
                Aumora tells you what is true about your portfolio and what it means. It doesn’t tell you what to buy,
                predict prices, or sell you a product. You decide.
              </p>
            </div>
            <div className="lp-ctas">
              <Link to="/demo" className="lp-btn">{demoCta}</Link>
              <Link to="/register" className="lp-btn lp-btn-ghost">Create a free account</Link>
            </div>
          </div>
        </section>
      </main>

      <footer className="lp-wrap lp-foot">
        <img src={logoDarkBlue} alt="Aumora" height={18} />
        <span>Portfolio analysis for people who’d rather understand than be told.</span>
        <Link to="/login" className="lp-navlink">Sign in</Link>
      </footer>
    </div>
  );
};

export default Landing;
