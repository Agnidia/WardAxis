# ADR 0042: Safari blocking rules from the policy

## Status

Accepted on 2026-12-22 (NET-027, #39). The device check of the acceptance criterion is open; see [Validation](#validation).

Amended on 2026-12-22 (NET-028, #40): rules follow a policy change, an older policy is refused, a withdrawal clears the rules, and the manifest has a third permission, `alarms`. See [ADR 0043](0043-safari-rule-updates.md), [D2](#d2-two-permissions-no-host-access-s1-s7) and [D3](#d3-the-native-handler-gives-rules-and-takes-nothing-s1-s2-s7).

Amended on 2026-12-23 (NET-029, #41): the handler also takes an install report, a reply names its policy, and the script reads the rules back. See [ADR 0044](0044-safari-rule-status.md).

## Context

NET-027 must block the policy's domains in Safari on macOS and iOS. The Safari Web Extension of [ADR 0005](0005-extension-shells.md) is a shell with no permissions. The acceptance criterion is: *given a policy domain, when it is opened in Safari, then it is blocked*.

Safari takes `declarativeNetRequest` rules from an extension, compiles them and applies them itself. No WardAxis code runs on the request path and the extension never learns which page was opened.

| Constraint | Source |
|---|---|
| An extension requests only the permissions it needs | App Review guideline 4.4.2 |
| Block rules need the `declarativeNetRequest` permission. Host access is for `redirect` and `modifyHeaders` | Apple, "Blocking content with your Safari web extension" |
| `sendNativeMessage` needs `nativeMessaging`. A content script cannot call it | Apple, "Messaging between the app and JavaScript in a Safari web extension" |
| Dynamic and session rules together: at most 30,000 | `WebExtensionConstants.h`, WebKit `main`, read on 2026-12-22 |
| `requestDomains: ["example.co"]` becomes the filter `\|\|example.co` with no end anchor, so it also matches `example.com` | `_WKWebExtensionDeclarativeNetRequestRule.mm`, WebKit `main`, read on 2026-12-22 |
| A `urlFilter` that starts with `\|\|` expects the host directly after the scheme, so `https://x@ads.example/` does not match `\|\|ads.example^`. `^` does not match the trailing dot of a fully qualified host | Same; the user info case confirmed with the WebKit of macOS 27.3 on 2026-12-22 |
| An audit policy or rule never changes traffic | [ADR 0023](0023-audit-only-mode.md) |
| The policy file in the App Group is untrusted | [ADR 0038](0038-url-filter.md) D3 |

WebKit `main` is not the shipped Safari. The device check confirms the matching on a real version.

Trust boundaries: TB2 (the app and the extension share the policy through the App Group) and TB6 (web pages, extension scripts and native messages). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| S1: A page reaches native code | Page script sends a crafted message to the native handler |
| S2: Fail open on the policy document | A truncated or deleted `policy.json` clears the installed rules |
| S3: A denied host escapes the filter | A page links to `https://x@blocked.example/` or `https://blocked.example./`, and the rule does not match |
| S4: A look-alike host is blocked | A deny on `example.co` blocks `example.com` |
| S5: A rule does more than block | A forged reply installs a redirect to an attacker's page |
| S6: A rule set over the limit is cut or refused by Safari without notice | Rules after number 30,000 are lost |
| S7: The extension reads pages, or a log holds a host | A broad host permission; a log line with a denied name |

## Decision

### D1: One compiler, in Swift (S3, S4, S6)

`SafariBlockingRules` in `WardAxisPolicy` builds on `URLFilterKeywords`, the compiler of [ADR 0038](0038-url-filter.md) D1. So both Safari and the URL filter block the same names, and a deny widens in the same way: the host and every subdomain.

Each host gives one rule with a `regexFilter`. For `ads.example`:

```
^[^:]+://+([^/]*[@.])?ads\.example\.?[:/]
```

| Part | Covers |
|---|---|
| `[^:]+://+` | Any scheme |
| `([^/]*[@.])?` | Nothing, user info or subdomain labels. It ends at `@` or `.`, so `notads.example` does not match, and it cannot cross the first `/` into a path or query |
| `ads\.example\.?` | The host, also written fully qualified |
| `[:/]` | The end of the host: a port or the path. WebKit always serializes a `/` after the authority |

Every rule has the action `block`, priority 1, and names all 11 resource types that Safari supports. `main_frame` is listed, because Apple documents no default. The same policy always gives the same rules and IDs. A policy that compiles to more than 30,000 rules is refused as a whole and never cut.

### D2: Two permissions, no host access (S1, S7)

The manifest requests `declarativeNetRequest` and `nativeMessaging`. `host_permissions` is empty and there is no content script. The extension cannot read a page, and a page has no script of ours to talk to. [ADR 0043](0043-safari-rule-updates.md) D4 adds `alarms`, which gives no access to a page.

### D3: The native handler gives rules and takes nothing (S1, S2, S7)

The background script sends `{"request":"rules"}`. The handler cancels every other message, except the install report of [ADR 0044](0044-safari-rule-status.md) D3. It reads the App Group document with `URLFilterPolicyReader` (bounded, no link followed, validated) and answers with one JSON string of a typed reply.

| Document | Reply | Installed rules |
|---|---|---|
| Accepted | `rules` with the list, empty for an audit policy | Replaced |
| Absent, refused or over the limit, after rules were installed | `unchanged` | Stay |
| Absent, refused or over the limit, before any were installed | `unchanged` | None: nothing is blocked, as with the empty prefilter of ADR 0038 D3 |

Deleting or damaging the file is therefore not a way to lift a block. Writing another valid document was, until [ADR 0043](0043-safari-rule-updates.md) D2 added the version check and served the accepted copy for a refused document. The log holds fixed reasons and counts only.

### D4: The script checks the reply and replaces the rules in one call (S2, S5)

`background.js` accepts only block rules of the exact shape in D1: the pattern, all 11 resource types and priority 1. One bad rule refuses the whole reply. It removes the old rules and adds the new ones in one `updateDynamicRules` call, so no moment without rules exists. Any error leaves the installed rules in place. The script runs when Safari loads the background page, at install and at browser start, and since [ADR 0043](0043-safari-rule-updates.md) D1 also on an alarm and a push.

## Alternatives considered

- **`urlFilter`, `\|\|host^` and `\|\|host.^`.** Short and fast to compile. Rejected (S3): user info in the URL passes both, so one character in a link opens a denied site.
- **`requestDomains`, one entry per host.** The natural field for a host list. Rejected (S4): the WebKit source shows a match with no end anchor.
- **A compiler in TypeScript.** The rules would be built next to the API that takes them. Rejected: a second implementation of the host rules can disagree with the first one, and it adds an npm supply chain.
- **A static ruleset in the bundle.** No native message. Rejected: the policy is not known at build time.
- **`allow` rules for allowed subdomains of a denied domain.** Safari could express them, unlike the URL filter. Rejected for now: the two components would then enforce different policies, and resolving priority outside the policy engine risks a wrong allow. Widening a deny is the fail-closed direction.
- **Clear the rules when the file is absent.** Rejected (S2): any member of the App Group could lift a block by deleting it.

## Consequences

- Blocking covers Safari only. Other browsers rely on the network providers.
- A policy change reaches Safari only when the background script starts again. Closed by [ADR 0043](0043-safari-rule-updates.md) D1.
- The handler accepts any valid document, whatever its revision. A process that can write to the App Group (on macOS, X2) can therefore lift every Safari block with an old policy or a new audit policy. [ADR 0043](0043-safari-rule-updates.md) D2 closes the replay; only a signed policy closes the forgery (roadmap ADR-011, Phase 5).
- The app writes the document only while the URL filter is configured. A user who turns on only the Safari extension gets no blocking.
- The app deletes the document when the URL filter configuration is removed, also when its consent is withdrawn. The Safari rules then stay until a new policy arrives or the user turns the extension off (threat T4 of [ADR 0041](0041-consent-activation.md), open for Safari). Closed by the withdrawal marker of [ADR 0043](0043-safari-rule-updates.md) D3.
- A document of at most 64 KiB holds fewer than 11,000 hosts and so as many rules: the limit is not reachable from a file today and guards a later, larger document bound. The app shows an overflow ([ADR 0044](0044-safari-rule-status.md) D1).
- When Safari cannot load a new rule set, WebKit `main` restores the old one and still reports success (S6). The old rules keep blocking. `background.js` finds it by reading the rules back ([ADR 0044](0044-safari-rule-status.md) D3).
- `defaultAction: deny` and deny rules without a host are not expressible, as in ADR 0038.
- A site opened by its IP address is not covered, and WebKit does not let a rule name content security policy reports.
- A policy may deny a single label such as `com`. It then blocks every `.com` site, as in ADR 0038.
- WebKit applies the rules to a private window only when the extension has private access, which the user gives in Safari. Without it, a private window is not covered. Safari on macOS 27.2.1 gave it when the extension was turned on (2026-12-22). Safari profiles are not checked yet.
- The user can pass a block. Safari's block page offers **Reload Without Content Blockers**, and one click opens the site (checked on macOS 27.2.1 on 2026-12-22). No extension API that removes the button is known to us. The rules protect a user who wants protection; they do not enforce policy against the user. Enforcement needs a network provider.
- The user turns the extension on in Safari. The app cannot do it, and block rules read no content, so no consent component is added ([ADR 0041](0041-consent-activation.md) D1). Prompt DLP reads page text and needs one.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `SafariBlockingRulesTests` (`WardAxisPolicy`) | Test | Rule shape and golden JSON, URLs that must match (subdomain, port, trailing dot, user info) and must not (look-alikes, a host in a path or query), audit, disabled and allow rules, the rule limit, determinism | D1 |
| `SafariRulesRequestTests`, `SafariRulesReplyTests` (`WardAxisPolicy`) | Test | Only the exact request is answered; absent, oversize, malformed, linked and accepted documents | D3 |
| `Tests/SafariExtension/background.test.mjs` | Test (`node --test`) | One replacing call, a refused reply and a native error keep the rules, concurrent starts | D4 |
| `EmbeddedBundlesTests` (`UnitTests`) | Test | The built manifest has exactly the reviewed permissions, no host access and no content script | D2 |
| The extension's own resources in a `WKWebExtensionController`, run by hand on macOS 27.3 on 2026-12-22 | Manual | 8 URLs of a denied host blocked (subdomain, port, trailing dot, case, user info) and 5 look-alikes not blocked. It is WebKit, not Safari | D1, D2, D4 |
| [Safari extension check](../TEST-DEVICES.md#safari-extension-check) | Manual | Acceptance criterion; subdomain, trailing dot, user info and look-alike URLs | D1–D4 |
