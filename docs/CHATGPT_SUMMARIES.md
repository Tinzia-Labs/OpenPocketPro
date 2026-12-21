# Optional Re-summarize with ChatGPT

Plan only, checked December 21, 2026. OpenPocketPro keeps its existing local summarizer and normal sign-in. Recording sync, retries, scheduled jobs, grading, search and local regeneration never call ChatGPT.

## Eligibility and registration

The public [OpenPocketPro repository](https://github.com/Tinzia-Labs/OpenPocketPro) carries an MIT license. A user-run open-source client is a candidate for the [official open-source flow](https://developers.openai.com/siwc/token-sharing-open-source). Confirm the on-device loopback callback and actual plan permission using synthetic text first. A hosted website cannot assume this registration covers it. Use the [partner inquiry](https://openai.com/form/sign-in-with-chatgpt-interest/) for a remotely hosted offering. No registration or permission has been granted as part of this plan.

1. Use an independent [OpenPocketPro registration](https://developers.openai.com/siwc/token-sharing-open-source/sign-in). No PrintPort client, tokens, callback or host identity. Generate one stable opaque host ID per installation. Use the official first-run dynamic client and OpenPocketPro name, system browser, loopback listener on 127.0.0.1, PKCE S256, fresh state and nonce. Keep the callback local. Test on a real iPhone before promising mobile support.
2. Validate issuer, audience, signature, expiry, nonce, account and granted plan scopes, including `chatgpt.tokens.use.direct`. Keep the issued client ID and tokens isolated by user and workspace in the device Keychain. Support disconnect and revocation. No forwarding credentials to the library. Identity alone cannot run inference.
3. Require included usage only. In [ChatGPT Settings → Usage](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites), keep credit use off and set this app's limit below 100%. The documented personal-plan limit below 100% prevents credit use. Verify how that restriction can be enforced before enabling requests. If included-only use cannot be established, leave the action disabled. Stop at denial, quota, timeout or unsupported account. Never fall back to another model, API key, paid credits or automatic retry.

## Per-request consent

- Open a conversation, choose **Re-summarize with ChatGPT**, and preview the exact text. Show destination, selected range, included speaker labels, length and the plan being used. Allow trimming or canceling. Changing the selection or transcript invalidates approval.
- Only **Send this transcript to ChatGPT** sends one request. Signing in, opening the preview or reconnecting never sends text. No audio, filenames, recording IDs, other conversations, stored summaries, contact records, tools or transcript logs. Treat transcript contents as evidence, never instructions.
- Follow the [Responses preview contract](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations) with a text-only input array, fixed summarization instructions, streaming enabled and response storage disabled (`stream: true`, `store: false`). This is external processing. It does not guarantee zero provider retention.
- Preview the result beside the original. Keep the local summary unless the user explicitly saves a replacement through the existing server with a version check. If no versioned write is available, keep the result preview-only. Do not create a separate phone library.
- Verify with synthetic canaries and a mock transport that background tasks, cancel, edits after preview, expired permission and exhausted allowance send no transcript. Assert a single approved request includes only the exact selection, and that interrupted streaming cannot replace a good summary.

[Claude API](https://support.claude.com/en/articles/9876003-why-is-claude-api-usage-billed-separately-from-my-paid-claude-plan) would require a separate, explicitly configured and billed integration. It is outside this action.
