//
//  background.js
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

// Trust boundary: the native reply is checked before it reaches declarativeNetRequest, so a faulty
// reply can neither redirect, allow or rewrite a request, and a refused one leaves the installed
// rules in place. An empty list is valid and clears them: an audit policy blocks nothing.
// No host, rule or reply is ever logged: they disclose the user's policy.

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

let pendingRefresh = null;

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

// Returns the replacement rule set, or null when the installed rules must stay. Throws on a reply
// that cannot be trusted; one bad rule refuses all of them.
function replacementRules(reply) {
    if (typeof reply !== "string" || reply.length > MAXIMUM_REPLY_LENGTH) {
        throw new Error("Refused reply");
    }
    const { status, rules } = JSON.parse(reply);
    if (status === "unchanged") {
        return null;
    }
    if (status !== "rules"
        || !Array.isArray(rules)
        || rules.length > MAXIMUM_RULE_COUNT
        || !rules.every(isBlockRule)
        || new Set(rules.map((rule) => rule.id)).size !== rules.length) {
        throw new Error("Refused reply");
    }
    return rules;
}

async function applyNativeRules() {
    // Safari ignores the application identifier and always reaches the containing app's handler.
    const reply = await browser.runtime.sendNativeMessage("application.id", { request: "rules" });
    const addRules = replacementRules(reply);
    if (addRules === null) {
        return;
    }
    const installed = await browser.declarativeNetRequest.getDynamicRules();
    // One call, so there is no moment without rules and a rejected set leaves the old one in place.
    await browser.declarativeNetRequest.updateDynamicRules({
        removeRuleIds: installed.map((rule) => rule.id),
        addRules,
    });
}

// Runs never overlap: two would each remove the IDs they read and then collide on the ones they add.
function refresh() {
    pendingRefresh ??= applyNativeRules()
        // The error is not logged: a parse or rule error can quote the reply.
        .catch(() => console.error("WardAxis could not refresh its blocking rules."))
        .finally(() => {
            pendingRefresh = null;
        });
    return pendingRefresh;
}

// Registered before any await, so the event that woke the background page is not lost.
browser.runtime.onInstalled.addListener(refresh);
browser.runtime.onStartup.addListener(refresh);
refresh();
