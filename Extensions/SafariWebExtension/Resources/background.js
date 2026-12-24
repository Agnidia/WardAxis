//
//  background.js
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

// Trust boundary: the native reply is checked before it reaches declarativeNetRequest, so a faulty
// reply can neither redirect, allow or rewrite a request, and a refused one leaves the installed
// rules in place. An empty list is valid and clears them: it comes from an audit policy or from a
// withdrawn one. A push from the app only asks for a check: rules come from the reply alone.
// The report back carries a fixed word and the checked `policy` only.
// No host, rule, reply, policy or push is ever logged: they disclose the user's policy.

"use strict";

// Bounds the parse. A policy document of 64 KiB gives a reply of about 3 MB, far below this.
const MAXIMUM_REPLY_LENGTH = 16 * 1024 * 1024;

// WebKit's limit on dynamic rules. A longer list is refused whole: truncating it would silently
// leave hosts unblocked.
const MAXIMUM_RULE_COUNT = 30000;

// The compiler's pattern around one host. Between the two parts only host labels and escaped dots
// pass, so no pattern can match more than one host and its subdomains.
const PATTERN_START = "^[^:]+://+([^/]*[@.])?";
const PATTERN_END = "\\.?[:/]";
const ESCAPED_HOST = /^[a-z0-9-]{1,63}(?:\\\.[a-z0-9-]{1,63}){0,126}$/;

// Kept as text: a number cannot hold every revision.
const POLICY_REVISION = /^[1-9][0-9]{0,18}$/;

// A rule that names fewer types would replace a working one and let the rest through.
const RESOURCE_TYPES = [
    "main_frame",
    "sub_frame",
    "stylesheet",
    "script",
    "image",
    "font",
    "xmlhttprequest",
    "ping",
    "media",
    "websocket",
    "other",
];

const ALARM_NAME = "refresh-rules";
const REPLY_TIMEOUT_MS = 20 * 1000;

let pendingRefresh = null;
let refreshAgain = false;
// Held for the life of the page, so the port is not collected while the app can still post to it.
let pushPort = null;

// An unknown key is refused, not dropped: it could change what the rule does.
function isObjectWithOnly(value, keys) {
    return typeof value === "object"
        && value !== null
        && !Array.isArray(value)
        && Object.keys(value).every((key) => keys.includes(key));
}

function isPositiveInteger(value) {
    return Number.isSafeInteger(value) && value > 0;
}

function isHostPattern(value) {
    return typeof value === "string"
        && value.startsWith(PATTERN_START)
        && value.endsWith(PATTERN_END)
        && ESCAPED_HOST.test(value.slice(PATTERN_START.length, -PATTERN_END.length));
}

function isBlockRule(rule) {
    return isObjectWithOnly(rule, ["id", "priority", "action", "condition"])
        && isPositiveInteger(rule.id)
        && rule.priority === 1
        && isObjectWithOnly(rule.action, ["type"])
        && rule.action.type === "block"
        && isObjectWithOnly(rule.condition, ["regexFilter", "resourceTypes"])
        && isHostPattern(rule.condition.regexFilter)
        && Array.isArray(rule.condition.resourceTypes)
        && rule.condition.resourceTypes.length === RESOURCE_TYPES.length
        && RESOURCE_TYPES.every((type, index) => rule.condition.resourceTypes[index] === type);
}

// A withdrawal only clears, so it can carry no rule.
function isServedPolicy(policy, rules) {
    if (policy === "withdrawn") {
        return rules.length === 0;
    }
    return typeof policy === "string" && POLICY_REVISION.test(policy);
}

// Returns the replacement rule set with its policy, or null when the installed rules must stay.
// Throws on a reply that cannot be trusted; one bad rule refuses all of them.
function replacementRules(reply) {
    if (typeof reply !== "string" || reply.length > MAXIMUM_REPLY_LENGTH) {
        throw new Error("Refused reply");
    }
    const { status, rules, policy } = JSON.parse(reply);
    if (status === "unchanged") {
        return null;
    }
    if (status !== "rules"
        || !Array.isArray(rules)
        || rules.length > MAXIMUM_RULE_COUNT
        || !rules.every(isBlockRule)
        || new Set(rules.map((rule) => rule.id)).size !== rules.length
        || !isServedPolicy(policy, rules)) {
        throw new Error("Refused reply");
    }
    return { rules, policy };
}

// Compares every field this script sets, so rules of an earlier build are replaced too.
function isInstalled(installed, rules) {
    if (installed.length !== rules.length) {
        return false;
    }
    const byID = new Map(installed.map((rule) => [rule.id, rule]));
    return rules.every((rule) => {
        const current = byID.get(rule.id);
        return current?.priority === rule.priority
            && current.action?.type === rule.action.type
            && current.condition?.regexFilter === rule.condition.regexFilter
            && current.condition.resourceTypes?.length === rule.condition.resourceTypes.length
            && rule.condition.resourceTypes.every((type) => current.condition.resourceTypes.includes(type));
    });
}

// A handler that never answers would otherwise hold every later refresh. A late reply is dropped.
async function nativeReply(message) {
    let timer;
    const timeout = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("No reply")), REPLY_TIMEOUT_MS);
    });
    try {
        // Safari ignores the application identifier and always reaches the containing app's handler.
        const reply = browser.runtime.sendNativeMessage("application.id", message);
        return await Promise.race([reply, timeout]);
    } finally {
        clearTimeout(timer);
    }
}

// Returns whether Safari holds `rules`. WebKit rolls a rule set that fails to load back to the old
// one and still reports success, so only a read-back shows it.
async function installRules(rules) {
    const installed = await browser.declarativeNetRequest.getDynamicRules();
    // Safari compiles the whole set again on every update.
    if (isInstalled(installed, rules)) {
        return true;
    }
    // One call, so there is no moment without rules and a rejected set leaves the old one in place.
    await browser.declarativeNetRequest.updateDynamicRules({
        removeRuleIds: installed.map((rule) => rule.id),
        addRules: rules,
    });
    return isInstalled(await browser.declarativeNetRequest.getDynamicRules(), rules);
}

// The answer is ignored, and a failure is not one of the refresh: the rules stay as they are.
async function reportStatus(report, policy) {
    try {
        await nativeReply({ report, policy });
    } catch {
        console.error("WardAxis could not report its rule status.");
    }
}

async function applyNativeRules() {
    const replacement = replacementRules(await nativeReply({ request: "rules" }));
    if (replacement === null) {
        return;
    }
    const isHeld = await installRules(replacement.rules).catch(() => false);
    await reportStatus(isHeld ? "installed" : "failed", replacement.policy);
    if (!isHeld) {
        throw new Error("Rules not installed");
    }
}

async function runRefreshes() {
    do {
        refreshAgain = false;
        // The error is not logged: a parse or rule error can quote the reply.
        await applyNativeRules().catch(() => console.error("WardAxis could not refresh its blocking rules."));
    } while (refreshAgain);
    // Cleared in the same turn as the last check, so no push falls between the two.
    pendingRefresh = null;
}

// Runs never overlap: two would each remove the IDs they read and then collide on the ones they add.
function refresh() {
    pendingRefresh ??= runRefreshes();
    return pendingRefresh;
}

// A running refresh may have read the older document, so one more run follows it.
function refreshAfterPush() {
    refreshAgain = pendingRefresh !== null;
    return refresh();
}

// Safari keeps alarms in memory, so each load creates it again, and the same name replaces it. A
// failure costs only the periodic check.
async function startPeriodicRefresh() {
    try {
        browser.alarms.onAlarm.addListener(refresh);
        await browser.alarms.create(ALARM_NAME, { periodInMinutes: 1 });
    } catch {
        console.error("WardAxis could not schedule its rule refresh.");
    }
}

// Only macOS apps can push, and an open port keeps the page loaded for longer, so iOS opens none.
// The message is untrusted and never read. A port that is missing, fails
// or disconnects is not reopened here: the alarm still checks, and the next load connects again.
async function listenForPush() {
    try {
        const { os } = await browser.runtime.getPlatformInfo();
        if (os !== "mac") {
            return;
        }
        pushPort = browser.runtime.connectNative?.("application.id") ?? null;
        pushPort?.onMessage.addListener(() => refreshAfterPush());
    } catch {
        pushPort = null;
    }
}

// Registered before any await, so the event that woke the background page is not lost.
browser.runtime.onInstalled.addListener(refresh);
browser.runtime.onStartup.addListener(refresh);
startPeriodicRefresh();
refresh();
listenForPush();
