//
//  background.test.mjs
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

// Contract: ADR 0042 D2 to D4. The script runs in its own realm against a fake `browser`, so
// every value it hands back is copied into this realm before it is compared.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, test } from "node:test";
import vm from "node:vm";

const RESOURCES = new URL("../../Extensions/SafariWebExtension/Resources/", import.meta.url);
const SOURCE = readFileSync(new URL("background.js", RESOURCES), "utf8");
const FAILURE_MESSAGE = "WardAxis could not refresh its blocking rules.";
const MAXIMUM_REPLY_LENGTH = 16 * 1024 * 1024;
const MAXIMUM_RULE_COUNT = 30000;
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

const pattern = (host) => `^[^:]+://+([^/]*[@.])?${host.replaceAll(".", "\\.")}\\.?[:/]`;

const plain = (value) => JSON.parse(JSON.stringify(value));

// Every fake call resolves through microtasks, which all drain before an immediate fires.
const settle = () => new Promise((resolve) => setImmediate(resolve));

function blockRule(id, host = `host${id}.example`) {
    return {
        id,
        priority: 1,
        action: { type: "block" },
        condition: { regexFilter: pattern(host), resourceTypes: [...RESOURCE_TYPES] },
    };
}

const blockRules = (count, host) => Array.from({ length: count }, (_, index) => blockRule(index + 1, host));

const rulesReply = (rules) => JSON.stringify({ status: "rules", rules });

function load(overrides = {}) {
    const calls = { sent: [], gets: 0, updates: [], logs: [] };
    const listeners = { installed: [], startup: [] };
    const fake = {
        send: async () => rulesReply([blockRule(1)]),
        get: async () => [],
        update: async () => {},
        ...overrides,
    };
    const browser = {
        runtime: {
            sendNativeMessage: (...args) => {
                calls.sent.push(args);
                return fake.send();
            },
            onInstalled: { addListener: (listener) => listeners.installed.push(listener) },
            onStartup: { addListener: (listener) => listeners.startup.push(listener) },
        },
        declarativeNetRequest: {
            getDynamicRules: () => {
                calls.gets += 1;
                return fake.get();
            },
            updateDynamicRules: (options) => {
                calls.updates.push(plain(options));
                return fake.update();
            },
        },
    };
    const console = Object.fromEntries(
        ["log", "info", "warn", "error", "debug", "trace"].map((level) => [
            level,
            (...args) => calls.logs.push({ level, args }),
        ]),
    );
    vm.runInNewContext(SOURCE, { browser, console });
    return { calls, listeners, fake };
}

async function loadAndSettle(overrides) {
    const loaded = load(overrides);
    await settle();
    return loaded;
}

function assertOneFixedError(calls) {
    assert.deepEqual(calls.logs, [{ level: "error", args: [FAILURE_MESSAGE] }]);
}

function assertRulesUntouched(calls) {
    assert.equal(calls.gets, 0, "getDynamicRules was called");
    assert.equal(calls.updates.length, 0, "updateDynamicRules was called");
}

async function assertRefused(reply) {
    const { calls } = await loadAndSettle({ send: async () => reply });
    assertRulesUntouched(calls);
    assertOneFixedError(calls);
}

describe("background page start", () => {
    test("loading asks the native handler for the rules and sends nothing else", async () => {
        const { calls } = await loadAndSettle();
        assert.equal(calls.sent.length, 1);
        const [, message, ...rest] = calls.sent[0];
        assert.deepEqual(plain(message), { request: "rules" });
        assert.equal(rest.length, 0);
    });

    test("install and startup listeners are registered before the first await", () => {
        const { listeners } = load();
        assert.equal(listeners.installed.length, 1);
        assert.equal(listeners.startup.length, 1);
    });
});

describe("accepted replies", () => {
    test("the installed rules are replaced by the new ones in one call", async () => {
        const rules = [blockRule(1, "ads.example"), blockRule(2, "tracker.example")];
        const { calls } = await loadAndSettle({
            send: async () => rulesReply(rules),
            get: async () => [blockRule(7), blockRule(2), blockRule(90)],
        });
        assert.equal(calls.gets, 1);
        assert.deepEqual(calls.updates, [{ removeRuleIds: [7, 2, 90], addRules: rules }]);
        assert.deepEqual(calls.logs, []);
    });

    test("the reply the Swift compiler writes is accepted and applied", async () => {
        // The Swift suite asserts that its compiler writes exactly this file.
        const golden = readFileSync(
            new URL("../../Packages/WardAxisPolicy/Tests/WardAxisPolicyTests/Fixtures/safari-rules-reply.json", import.meta.url),
            "utf8",
        ).trimEnd();
        const { calls } = await loadAndSettle({ send: async () => golden, get: async () => [blockRule(7)] });
        const { rules } = JSON.parse(golden);
        assert.equal(rules.length, 2);
        assert.deepEqual(calls.updates, [{ removeRuleIds: [7], addRules: rules }]);
        assert.deepEqual(calls.logs, []);
    });

    test("an empty rule list clears the installed rules", async () => {
        const { calls } = await loadAndSettle({
            send: async () => rulesReply([]),
            get: async () => [blockRule(7), blockRule(9)],
        });
        assert.deepEqual(calls.updates, [{ removeRuleIds: [7, 9], addRules: [] }]);
        assert.deepEqual(calls.logs, []);
    });

    test("an unchanged reply leaves the installed rules alone without an error", async () => {
        const { calls } = await loadAndSettle({ send: async () => JSON.stringify({ status: "unchanged" }) });
        assertRulesUntouched(calls);
        assert.deepEqual(calls.logs, []);
    });

    test("exactly 30,000 rules are accepted", async () => {
        const { calls } = await loadAndSettle({ send: async () => rulesReply(blockRules(MAXIMUM_RULE_COUNT)) });
        assert.equal(calls.updates.length, 1);
        assert.equal(calls.updates[0].addRules.length, MAXIMUM_RULE_COUNT);
        assert.deepEqual(calls.logs, []);
    });

    test("the largest reply a full set of longest host names makes is accepted", async () => {
        const host = `${["a", "b", "c"].map((letter) => letter.repeat(63)).join(".")}.${"d".repeat(61)}`;
        assert.equal(host.length, 253);
        const reply = rulesReply(blockRules(MAXIMUM_RULE_COUNT, host));
        const { calls } = await loadAndSettle({ send: async () => reply });
        assert.equal(calls.updates.length, 1);
        assert.deepEqual(calls.logs, []);
    });

    test("a reply exactly at the length bound is accepted", async () => {
        const reply = rulesReply([blockRule(1)]).padEnd(MAXIMUM_REPLY_LENGTH, " ");
        const { calls } = await loadAndSettle({ send: async () => reply });
        assert.equal(calls.updates.length, 1);
    });
});

describe("refused replies keep the installed rules", () => {
    const valid = rulesReply([blockRule(1)]);

    const envelopes = [
        ["no reply", undefined],
        ["a null value", null],
        ["a number", 1],
        ["an already parsed object", { status: "rules", rules: [] }],
        ["an array that would stringify to a valid reply", [valid]],
        ["an empty string", ""],
        ["invalid JSON naming a host", '{"status":"rules","rules":[blocked.example'],
        ["truncated JSON", valid.slice(0, -1)],
        ["the JSON value null", "null"],
        ["a JSON array", "[]"],
        ["a JSON string", '"unchanged"'],
        ["a missing status", JSON.stringify({ rules: [] })],
        ["an unknown status", JSON.stringify({ status: "replace", rules: [] })],
        ["missing rules", JSON.stringify({ status: "rules" })],
        ["null rules", JSON.stringify({ status: "rules", rules: null })],
        ["rules that are an object", JSON.stringify({ status: "rules", rules: {} })],
        ["rules that are a string", JSON.stringify({ status: "rules", rules: "" })],
    ];
    for (const [name, reply] of envelopes) {
        test(`${name} is refused`, () => assertRefused(reply));
    }

    test("a valid reply one character over the length bound is refused", async () => {
        const reply = valid.padEnd(MAXIMUM_REPLY_LENGTH + 1, " ");
        await assertRefused(reply);
    });

    test("30,001 valid rules are refused whole, not truncated", async () => {
        const reply = rulesReply(blockRules(MAXIMUM_RULE_COUNT + 1));
        assert.ok(reply.length <= MAXIMUM_REPLY_LENGTH, "the count must be the only reason to refuse");
        await assertRefused(reply);
    });

    test("two rules with the same id are refused", () =>
        assertRefused(rulesReply([blockRule(1, "a.example"), blockRule(1, "b.example")])));

    const badRules = [
        ["a rule that is null", () => null],
        ["a rule that is an array", () => []],
        ["a rule that is a string", () => "block"],
        ["a missing id", (rule) => delete rule.id],
        ["a zero id", (rule) => (rule.id = 0)],
        ["a negative id", (rule) => (rule.id = -1)],
        ["a fractional id", (rule) => (rule.id = 1.5)],
        ["a string id", (rule) => (rule.id = "2")],
        ["an id beyond the safe integers", (rule) => (rule.id = 2 ** 53)],
        ["a missing priority", (rule) => delete rule.priority],
        ["a zero priority", (rule) => (rule.priority = 0)],
        ["a priority other than 1", (rule) => (rule.priority = 2)],
        ["a fractional priority", (rule) => (rule.priority = 1.5)],
        ["a missing action", (rule) => delete rule.action],
        ["a null action", (rule) => (rule.action = null)],
        ["a redirect action", (rule) => (rule.action.type = "redirect")],
        ["an allow action", (rule) => (rule.action.type = "allow")],
        ["an allowAllRequests action", (rule) => (rule.action.type = "allowAllRequests")],
        ["a modifyHeaders action", (rule) => (rule.action.type = "modifyHeaders")],
        ["an upgradeScheme action", (rule) => (rule.action.type = "upgradeScheme")],
        ["an extra rule key", (rule) => (rule.extra = true)],
        ["an extra action key", (rule) => (rule.action.redirect = { url: "https://attacker.example/" })],
        ["an extra condition key", (rule) => (rule.condition.excludedRequestDomains = ["host2.example"])],
        ["a missing condition", (rule) => delete rule.condition],
        ["a null condition", (rule) => (rule.condition = null)],
        ["a missing regexFilter", (rule) => delete rule.condition.regexFilter],
        ["a urlFilter next to the pattern", (rule) => (rule.condition.urlFilter = "||a.example^")],
        ["a pattern that would stringify to a valid one", (rule) => (rule.condition.regexFilter = [pattern("a.example")])],
        ["a pattern that matches everything", (rule) => (rule.condition.regexFilter = ".*")],
        ["a pattern with no host", (rule) => (rule.condition.regexFilter = pattern(""))],
        ["a pattern with no start", (rule) => (rule.condition.regexFilter = pattern("a.example").slice(1))],
        ["a pattern with no end", (rule) => (rule.condition.regexFilter = pattern("a.example").slice(0, -1))],
        ["a pattern with text after its end", (rule) => (rule.condition.regexFilter = `${pattern("a.example")}\n`)],
        ["a pattern with a wildcard in the host", (rule) => (rule.condition.regexFilter = pattern("a*.example"))],
        ["a pattern with an alternative host", (rule) => (rule.condition.regexFilter = pattern("a|b"))],
        ["a pattern with an unescaped dot", (rule) => (rule.condition.regexFilter = pattern("HOST").replace("HOST", "a.example"))],
        ["a pattern with an empty label", (rule) => (rule.condition.regexFilter = pattern("a..example"))],
        ["a pattern with an uppercase host", (rule) => (rule.condition.regexFilter = pattern("A.example"))],
        ["a pattern with a path", (rule) => (rule.condition.regexFilter = pattern("a.example/path"))],
        ["a pattern with an over-long label", (rule) => (rule.condition.regexFilter = pattern("a".repeat(64)))],
        ["missing resourceTypes", (rule) => delete rule.condition.resourceTypes],
        ["empty resourceTypes", (rule) => (rule.condition.resourceTypes = [])],
        ["resourceTypes that are a string", (rule) => (rule.condition.resourceTypes = "main_frame")],
        ["a missing resource type", (rule) => rule.condition.resourceTypes.pop()],
        ["a repeated resource type", (rule) => (rule.condition.resourceTypes[10] = "main_frame")],
        ["an empty resource type", (rule) => (rule.condition.resourceTypes[10] = "")],
        ["a resource type that is not a string", (rule) => (rule.condition.resourceTypes[10] = 1)],
    ];
    for (const [name, spoil] of badRules) {
        test(`${name} among valid rules refuses all of them`, async () => {
            const bad = blockRule(2);
            // A case either edits the rule in place or returns the value that stands in for it.
            const replacement = spoil.length === 0 ? spoil() : (spoil(bad), bad);
            await assertRefused(rulesReply([blockRule(1), replacement, blockRule(3)]));
        });
    }

    test("a __proto__ key in a rule is refused as an unknown key", async () => {
        const reply = rulesReply([blockRule(1)]).replace('"id":1', '"id":1,"__proto__":{}');
        await assertRefused(reply);
    });
});

describe("browser API failures", () => {
    const failure = () => Promise.reject(new Error("blocked.example could not be handled"));

    for (const [name, override, expected] of [
        ["sendNativeMessage", "send", { gets: 0, updates: 0 }],
        ["getDynamicRules", "get", { gets: 1, updates: 0 }],
        ["updateDynamicRules", "update", { gets: 1, updates: 1 }],
    ]) {
        test(`a rejected ${name} logs one fixed message with no host and is handled`, async (context) => {
            const unhandled = [];
            const collect = (reason) => unhandled.push(reason);
            process.on("unhandledRejection", collect);
            context.after(() => process.off("unhandledRejection", collect));

            const { calls } = await loadAndSettle({ [override]: failure });
            await settle();

            assert.deepEqual(unhandled, []);
            assertOneFixedError(calls);
            assert.equal(calls.gets, expected.gets);
            assert.equal(calls.updates.length, expected.updates);
        });
    }
});

describe("concurrent and repeated triggers", () => {
    test("triggers during a pending native reply join the running refresh", async () => {
        const reply = Promise.withResolvers();
        const { calls, listeners } = load({ send: () => reply.promise });

        const joined = [listeners.installed[0](), listeners.startup[0]()];
        assert.equal(calls.sent.length, 1);

        reply.resolve(rulesReply([blockRule(1)]));
        await Promise.all(joined);

        assert.equal(calls.sent.length, 1);
        assert.equal(calls.gets, 1);
        assert.equal(calls.updates.length, 1);
    });

    test("a trigger while the rules are being replaced joins the running refresh", async () => {
        const update = Promise.withResolvers();
        const { calls, listeners } = await loadAndSettle({ update: () => update.promise });
        assert.equal(calls.updates.length, 1);

        let finished = false;
        const joined = listeners.startup[0]().then(() => (finished = true));
        await settle();
        assert.equal(finished, false);
        assert.equal(calls.sent.length, 1);

        update.resolve();
        await joined;
        assert.equal(calls.updates.length, 1);
    });

    test("a trigger after a successful run asks again", async () => {
        const { calls, listeners } = await loadAndSettle();
        await listeners.startup[0]();
        assert.equal(calls.sent.length, 2);
        assert.equal(calls.updates.length, 2);
    });

    test("a trigger after a failed run asks again and applies the rules", async () => {
        const { calls, listeners, fake } = await loadAndSettle({
            send: () => Promise.reject(new Error("unavailable")),
        });
        assertRulesUntouched(calls);

        fake.send = async () => rulesReply([blockRule(5)]);
        await listeners.installed[0]();

        assert.equal(calls.sent.length, 2);
        assert.deepEqual(calls.updates, [{ removeRuleIds: [], addRules: [blockRule(5)] }]);
        assertOneFixedError(calls);
    });
});

describe("manifest", () => {
    const manifest = JSON.parse(readFileSync(new URL("manifest.json", RESOURCES), "utf8"));

    test("requests exactly the rule and native messaging permissions", () => {
        assert.deepEqual([...manifest.permissions].sort(), ["declarativeNetRequest", "nativeMessaging"]);
        assert.ok(!("optional_permissions" in manifest));
    });

    test("has no host access", () => {
        assert.deepEqual(manifest.host_permissions, []);
        assert.ok(!("optional_host_permissions" in manifest));
    });

    test("gives web pages nothing to talk to", () => {
        for (const key of ["content_scripts", "externally_connectable", "web_accessible_resources"]) {
            assert.ok(!(key in manifest), `${key} is declared`);
        }
    });

    test("runs background.js as its only background script", () => {
        assert.deepEqual(manifest.background.scripts, ["background.js"]);
        assert.ok(!("service_worker" in manifest.background));
        assert.ok(!("page" in manifest.background));
    });
});
