import { useState } from "react";
import { api } from "../api";
import { t } from "../i18n";
import { openSafeUrl } from "../security";
import { Capsule, Card, Copy, ErrorBox, Pill, Qr } from "../ui";

interface ProviderSpec {
  id: "gemini" | "chatgpt" | "claude";
  name: string;
  accent: string;
  badgeText: string;
  descriptionKey: string;
  portalUrl: string;
  cliCommand: string;
  iconPath: string;
}

const PROVIDERS: ProviderSpec[] = [
  {
    id: "gemini",
    name: "Gemini",
    accent: "#2979FF",
    badgeText: "Google Account · OAuth",
    descriptionKey: "Sign in directly with your Google account in Poki — no API key or billing token required.",
    portalUrl: "https://gemini.google.com",
    cliCommand: "poki login --auth gemini",
    iconPath: "M12 2C12.7 7.3 16.7 11.3 22 12C16.7 12.7 12.7 16.7 12 22C11.3 16.7 7.3 12.7 2 12C7.3 11.3 11.3 7.3 12 2Z",
  },
  {
    id: "chatgpt",
    name: "ChatGPT",
    accent: "#10A37F",
    badgeText: "ChatGPT Account · OAuth",
    descriptionKey: "Use your personal ChatGPT account (Plus, Pro, or Team) for both text tasks and live voice.",
    portalUrl: "https://chatgpt.com",
    cliCommand: "poki login --auth chatgpt",
    iconPath: "M12 3a6 6 0 00-5.2 3A5.5 5.5 0 004 15.8 6 6 0 0012 21a6 6 0 005.2-3A5.5 5.5 0 0020 8.2 6 6 0 0012 3zm0 4.5a4.5 4.5 0 110 9 4.5 4.5 0 010-9z",
  },
  {
    id: "claude",
    name: "Claude",
    accent: "#D97757",
    badgeText: "Claude Account · OAuth",
    descriptionKey: "Connect your personal claude.ai account directly inside Poki’s encrypted Keychain without API keys.",
    portalUrl: "https://claude.ai",
    cliCommand: "poki login --auth claude",
    iconPath: "M12 2l2.1 6.7L21 7l-4.8 5 4.8 5-6.9-1.7L12 22l-2.1-6.7L3 17l4.8-5L3 7l6.9 1.7L12 2z",
  },
];

export default function Models() {
  const [selected, setSelected] = useState<ProviderSpec["id"]>("gemini");
  const [qr, setQr] = useState<string | null>(null);
  const [qrTarget, setQrTarget] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busyQr, setBusyQr] = useState(false);

  const showPhoneLinkQr = async (providerId: ProviderSpec["id"]) => {
    setError(null);
    setBusyQr(true);
    const deepLink = `poki://models?connect=${providerId}`;
    try {
      const svg = await api.qrSvg(deepLink);
      setQr(svg);
      setQrTarget(deepLink);
    } catch {
      setQr(null);
      setQrTarget(deepLink);
    } finally {
      setBusyQr(false);
    }
  };

  const active = PROVIDERS.find((p) => p.id === selected) ?? PROVIDERS[0];

  return (
    <>
      <h1 className="page-title">{t("AI Accounts")}</h1>
      <p className="page-sub">
        {t("Link your personal Gemini, ChatGPT, or Claude account directly — no API keys required. Sessions stay encrypted in your iPhone’s hardware Keychain.")}
      </p>
      <ErrorBox error={error} />

      <div className="provider-grid">
        {PROVIDERS.map((p) => {
          const isSelected = p.id === selected;
          return (
            <button
              key={p.id}
              type="button"
              className={`provider-tile ${isSelected ? "selected" : ""}`}
              onClick={() => {
                setSelected(p.id);
                setQr(null);
                setQrTarget(null);
              }}
            >
              <div className="provider-head">
                <span className="provider-badge" style={{ background: p.accent }}>
                  <svg viewBox="0 0 24 24" fill="currentColor">
                    <path d={p.iconPath} />
                  </svg>
                </span>
                <div className="grow">
                  <b>{p.name}</b>
                  <small>{t(p.badgeText)}</small>
                </div>
                <Pill tone={isSelected ? "ok" : ""}>{t(isSelected ? "Selected" : "No API")}</Pill>
              </div>
              <p className="muted small provider-desc">{t(p.descriptionKey)}</p>
            </button>
          );
        })}
      </div>

      <Card>
        <div className="row between wrap">
          <div className="grow">
            <h2 style={{ margin: 0 }}>{`${t("Link on iPhone")}: ${active.name}`}</h2>
            <p className="muted small" style={{ margin: "4px 0 0" }}>
              {t("In Poki on your iPhone, open Settings › Models & Accounts and tap Link next to your account, or scan the direct shortcut QR.")}
            </p>
          </div>
          <div className="row wrap">
            <Capsule onClick={() => showPhoneLinkQr(active.id)} disabled={busyQr}>
              {busyQr ? "…" : t("Open on iPhone (QR)")}
            </Capsule>
            <Capsule
              kind="ghost"
              onClick={() => openSafeUrl(active.portalUrl).catch((e) => setError(String(e?.message ?? e)))}
            >
              {`${t("Verify Account on")} ${active.name}`}
            </Capsule>
          </div>
        </div>

        {(qr || qrTarget) && (
          <>
            <div className="hair" />
            <div className="row wrap" style={{ alignItems: "flex-start" }}>
              {qr && <Qr svg={qr} />}
              <div className="grow stack">
                <p style={{ margin: 0 }}>
                  {t("Scan with your iPhone Camera to jump straight to Personal Account Linking inside Poki.")}
                </p>
                <div className="row wrap">
                  <code className="mono">{qrTarget}</code>
                  {qrTarget && <Copy text={qrTarget} />}
                </div>
              </div>
            </div>
          </>
        )}
      </Card>

      <Card>
        <h2>{t("Link on This Computer (Poki Agent CLI)")}</h2>
        <p className="muted small">
          {t("If you also run Poki Agent from this computer, link the same personal account via OAuth in your terminal without any API key:")}
        </p>
        <div className="row between wrap">
          <code className="input mono" style={{ display: "inline-flex", alignItems: "center", width: "auto", flex: 1 }}>
            {active.cliCommand}
          </code>
          <Copy text={active.cliCommand} />
        </div>
      </Card>
    </>
  );
}
