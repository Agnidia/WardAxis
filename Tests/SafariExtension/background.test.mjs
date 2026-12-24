//
//  background.test.mjs
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

// Contract: ADR 0042 D2 to D4, ADR 0043 D1 and D4 and ADR 0044 D3. The script runs in its own realm against a fake `browser`, so
// every value it hands back is copied into this realm before it is compared.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, test } from "node:test";
import vm from "node:vm";

const RESOURCES = new URL("../../Extensions/SafariWebExtension/Resources/", import.meta.url);
const SOURCE = readFileSync(new URL("background.js", RESOURCES), "utf8");
const FAILURE_MESSAGE = "WardAxis could not refresh its blocking rules.";
const SCHEDULE_FAILURE_MESSAGE = "WardAxis could not schedule its rule refresh.";
const REPORT_FAILURE_MESSAGE = "WardAxis could not report its rule status.";
const POLICY = "7";
// The reply of a withdrawn policy, exactly as the Swift suite asserts the handler writes it.
const WITHDRAWN_REPLY = '{"policy":"withdrawn","rules":[],"status":"rules"}';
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

const rulesReply = (rules, policy = POLICY) => JSON.stringify({ status: "rules", rules, policy });

const report = (result, policy = POLICY) => ({ report: result, policy });

const reportsSent = (calls) => calls.reports.map(([, message]) => plain(message));

// An override of `null` for `connect` or `create` removes that API, as on a platform without it.
// `installed` seeds the rule store and `get` receives a copy of it. `commit` gives what the store
// holds after an update that succeeds, so a test can model WebKit restoring the old set.
// Rule requests are counted in `sent`, install reports in `reports`.
function load({ installed = [], ...overrides } = {}) {
    const calls = { reports: [], sent: [], gets: 0, updates: [], logs: [], alarms: [], connects: [] };
    const listeners = { installed: [], startup: [], alarm: [], push: [], disconnect: [] };
    const event = (name) => ({ addListener: (listener) => listeners[name].push(listener) });
    const store = { rules: plain(installed) };
    const fake = {
        send: async () => rulesReply([blockRule(1)]),
        report: async () => '{"status":"received"}',
        get: async (rules) => rules,
        update: async () => {},
        commit: (rules, { removeRuleIds, addRules }) => {
            const removed = new Set(removeRuleIds);
            return [...rules.filter((rule) => !removed.has(rule.id)), ...addRules];
        },
        create: async () => {},
        platform: async () => ({ os: "mac" }),
        // Unreferenced, so a reply that never comes does not keep the test process alive.
        setTimeout: (...args) => setTimeout(...args).unref(),
        clearTimeout,
        connect: () => ({ onMessage: event("push"), onDisconnect: event("disconnect") }),
        ...overrides,
    };
    const browser = {
        runtime: {
            sendNativeMessage: (...args) => {
                if (Object.hasOwn(args[1], "report")) {
                    calls.reports.push(args);
                    return fake.report();
                }
                calls.sent.push(args);
                return fake.send();
            },
            getPlatformInfo: () => fake.platform(),
            onInstalled: event("installed"),
            onStartup: event("startup"),
        },
        declarativeNetRequest: {
            getDynamicRules: () => {
                calls.gets += 1;
                return fake.get(plain(store.rules));
            },
            updateDynamicRules: async (options) => {
                const update = plain(options);
                calls.updates.push(update);
                await fake.update(update);
                store.rules = fake.commit(store.rules, update);
            },
        },
    };
    if (fake.connect !== null) {
        browser.runtime.connectNative = (...args) => {
            calls.connects.push(args);
            return fake.connect();
        };
    }
    if (fake.create !== null) {
        browser.alarms = {
            create: (...args) => {
                calls.alarms.push(plain(args));
                return fake.create();
            },
            onAlarm: event("alarm"),
        };
    }
    const console = Object.fromEntries(
        ["log", "info", "warn", "error", "debug", "trace"].map((level) => [
            level,
            (...args) => calls.logs.push({ level, args }),
        ]),
    );
    vm.runInNewContext(SOURCE, {
        browser,
        console,
        setTimeout: fake.setTimeout,
        clearTimeout: fake.clearTimeout,
    });
    return { calls, listeners, fake, store };
}

// Every native request stays pending until the test settles it, in the order it was made.
function loadWithPendingReplies(overrides = {}) {
    const replies = [];
    const loaded = load({
        send: () => {
            const reply = Promise.withResolvers();
            replies.push(reply);
            return reply.promise;
        },
        ...overrides,
    });
    return { ...loaded, replies };
}

// No timer fires until the test calls it.
function loadWithHeldTimers(overrides = {}) {
    const timers = [];
    const loaded = load({
        setTimeout: (callback, delay) => timers.push({ callback, delay }),
        clearTimeout: () => {},
        ...overrides,
    });
    return { ...loaded, timers };
}

function collectUnhandledRejections(context) {
    const unhandled = [];
    const collect = (reason) => unhandled.push(reason);
    process.on("unhandledRejection", collect);
    context.after(() => process.off("unhandledRejection", collect));
    return unhandled;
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
    assert.equal(calls.reports.length, 0, "a report was sent");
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

    test("install, startup and alarm listeners are registered before the first await", () => {
        const { listeners } = load();
        assert.equal(listeners.installed.length, 1);
        assert.equal(listeners.startup.length, 1);
        assert.equal(listeners.alarm.length, 1);
    });

    test("loading creates one alarm with a period of one minute, and later checks create no other", async () => {
        const { calls, listeners } = await loadAndSettle();
        await listeners.alarm[0]({ name: "refresh-rules" });
        await listeners.startup[0]();
        assert.deepEqual(calls.alarms, [["refresh-rules", { periodInMinutes: 1 }]]);
    });

    test("loading opens one port to the native app", async () => {
        const { calls } = await loadAndSettle();
        assert.deepEqual(plain(calls.connects), [["application.id"]]);
    });
});

describe("accepted replies", () => {
    test("the installed rules are replaced by the new ones in one call", async () => {
        const rules = [blockRule(1, "ads.example"), blockRule(2, "tracker.example")];
        const { calls } = await loadAndSettle({
            send: async () => rulesReply(rules),
            installed: [blockRule(7), blockRule(2), blockRule(90)],
        });
        assert.equal(calls.gets, 2, "one read before the update and one after it");
        assert.deepEqual(calls.updates, [{ removeRuleIds: [7, 2, 90], addRules: rules }]);
        assert.deepEqual(calls.logs, []);
    });

    test("the reply the Swift compiler writes is accepted and applied", async () => {
        // The Swift suite asserts that its compiler writes exactly this file.
        const golden = readFileSync(
            new URL("../../Packages/WardAxisPolicy/Tests/WardAxisPolicyTests/Fixtures/safari-rules-reply.json", import.meta.url),
            "utf8",
        ).trimEnd();
        const { calls } = await loadAndSettle({ send: async () => golden, installed: [blockRule(7)] });
        const { rules, policy } = JSON.parse(golden);
        assert.equal(rules.length, 2);
        assert.deepEqual(calls.updates, [{ removeRuleIds: [7], addRules: rules }]);
        assert.deepEqual(reportsSent(calls), [report("installed", policy)]);
        assert.deepEqual(calls.logs, []);
    });

    test("an empty rule list clears the installed rules", async () => {
        const { calls } = await loadAndSettle({
            send: async () => rulesReply([]),
            installed: [blockRule(7), blockRule(9)],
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
        ["an already parsed object", { status: "rules", rules: [], policy: POLICY }],
        ["an array that would stringify to a valid reply", [valid]],
        ["an empty string", ""],
        ["invalid JSON naming a host", '{"status":"rules","rules":[blocked.example'],
        ["truncated JSON", valid.slice(0, -1)],
        ["the JSON value null", "null"],
        ["a JSON array", "[]"],
        ["a JSON string", '"unchanged"'],
        ["a missing status", JSON.stringify({ rules: [], policy: POLICY })],
        ["an unknown status", JSON.stringify({ status: "replace", rules: [], policy: POLICY })],
        ["missing rules", JSON.stringify({ status: "rules", policy: POLICY })],
        ["null rules", JSON.stringify({ status: "rules", rules: null, policy: POLICY })],
        ["rules that are an object", JSON.stringify({ status: "rules", rules: {}, policy: POLICY })],
        ["rules that are a string", JSON.stringify({ status: "rules", rules: "", policy: POLICY })],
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

    const policies = [
        ["a missing policy", undefined],
        ["a null policy", null],
        ["a policy that is a number", 7],
        ["a policy that would stringify to a valid one", ["7"]],
        ["an empty policy", ""],
        ["a zero policy", "0"],
        ["a policy with a leading zero", "07"],
        ["a signed policy", "+7"],
        ["a fractional policy", "7.0"],
        ["a policy of 20 digits", "1".repeat(20)],
        ["a policy with a trailing line feed", "7\n"],
        ["a withdrawal in another case", "Withdrawn"],
    ];
    for (const [name, policy] of policies) {
        test(`${name} is refused`, () =>
            assertRefused(JSON.stringify({ status: "rules", rules: [blockRule(1)], policy })));
    }

    test("a withdrawal that carries a rule is refused", () =>
        assertRefused(rulesReply([blockRule(1)], "withdrawn")));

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
        ["sendNativeMessage", "send", { gets: 0, updates: 0, reports: [] }],
        ["getDynamicRules", "get", { gets: 1, updates: 0, reports: [report("failed")] }],
        ["updateDynamicRules", "update", { gets: 1, updates: 1, reports: [report("failed")] }],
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
            assert.deepEqual(reportsSent(calls), expected.reports);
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
        assert.equal(calls.gets, 2);
        assert.equal(calls.updates.length, 1);
        assert.equal(calls.reports.length, 1);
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
        const { calls, listeners, fake } = await loadAndSettle();
        fake.send = async () => rulesReply([blockRule(2)]);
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

describe("periodic and pushed checks", () => {
    test("an alarm asks again and applies what changed", async () => {
        const { calls, listeners, fake } = await loadAndSettle();
        fake.send = async () => rulesReply([blockRule(2)]);

        await listeners.alarm[0]({ name: "refresh-rules" });

        assert.equal(calls.sent.length, 2);
        assert.deepEqual(calls.updates.at(-1), { removeRuleIds: [1], addRules: [blockRule(2)] });
    });

    test("a push asks again without reading or logging the message", async () => {
        const { calls, listeners } = await loadAndSettle();
        const reads = [];
        const trap = (name) => () => {
            reads.push(name);
            throw new Error("the message was read");
        };
        const message = new Proxy({}, { get: trap("get"), has: trap("has"), ownKeys: trap("ownKeys") });

        listeners.push[0](message);
        await settle();

        assert.equal(calls.sent.length, 2);
        assert.deepEqual(reads, []);
        assert.deepEqual(calls.logs, []);
    });

    test("rules carried by a push are never installed", async () => {
        const { calls, listeners } = await loadAndSettle({ send: async () => JSON.stringify({ status: "unchanged" }) });

        listeners.push[0]({ status: "rules", rules: [blockRule(9, "attacker.example")] });
        listeners.push[0](WITHDRAWN_REPLY);
        await settle();

        assertRulesUntouched(calls);
        assert.deepEqual(plain(calls.sent.at(-1)[1]), { request: "rules" });
    });

    for (const count of [1, 3]) {
        test(`${count} push(es) during a refresh give exactly one more run, with the newer reply`, async () => {
            const { calls, listeners, replies } = loadWithPendingReplies();
            await settle();

            for (let index = 0; index < count; index += 1) {
                listeners.push[0]({});
            }
            assert.equal(calls.sent.length, 1);

            replies[0].resolve(rulesReply([blockRule(1, "old.example")]));
            await settle();
            assert.equal(calls.sent.length, 2);

            replies[1].resolve(rulesReply([blockRule(1, "new.example")]));
            await settle();
            assert.equal(calls.sent.length, 2);
            assert.deepEqual(calls.updates.at(-1).addRules, [blockRule(1, "new.example")]);
        });
    }

    test("a push during the run that a push started gives one more run again", async () => {
        const { calls, listeners, replies } = loadWithPendingReplies();
        await settle();

        listeners.push[0]({});
        replies[0].resolve(rulesReply([]));
        await settle();
        listeners.push[0]({});
        replies[1].resolve(rulesReply([]));
        await settle();
        assert.equal(calls.sent.length, 3);

        replies[2].resolve(rulesReply([]));
        await settle();
        assert.equal(calls.sent.length, 3);
    });

    test("a push while the rules are being replaced gives one more run after the update", async () => {
        const update = Promise.withResolvers();
        const { calls, listeners } = await loadAndSettle({ update: () => update.promise });

        listeners.push[0]({});
        await settle();
        assert.equal(calls.sent.length, 1);

        update.resolve();
        await settle();
        assert.equal(calls.sent.length, 2);
    });

    test("a push during a refresh that fails still gives one more run", async () => {
        const { calls, listeners, replies } = loadWithPendingReplies();
        await settle();

        listeners.push[0]({});
        replies[0].reject(new Error("blocked.example could not be handled"));
        await settle();
        assert.equal(calls.sent.length, 2);

        replies[1].resolve(rulesReply([blockRule(1)]));
        await settle();
        assert.equal(calls.updates.length, 1);
        assertOneFixedError(calls);
    });

    test("alarm, startup and install during a refresh join it and add no run", async () => {
        const { calls, listeners, replies } = loadWithPendingReplies();

        const joined = [listeners.alarm[0](), listeners.startup[0](), listeners.installed[0]()];
        replies[0].resolve(rulesReply([blockRule(1)]));
        await Promise.all(joined);
        await settle();

        assert.equal(calls.sent.length, 1);
    });

    test("an alarm after a push does not cancel the run the push asked for", async () => {
        const { calls, listeners, replies } = loadWithPendingReplies();
        await settle();

        listeners.push[0]({});
        listeners.alarm[0]();
        replies[0].resolve(rulesReply([]));
        await settle();

        assert.equal(calls.sent.length, 2);
    });
});

describe("a channel that fails leaves the refresh working", () => {
    const rejected = () => Promise.reject(new Error("blocked.example could not be handled"));
    const thrown = () => {
        throw new Error("blocked.example could not be handled");
    };

    for (const [name, connect] of [
        ["no connectNative", null],
        ["a connectNative that throws", thrown],
        ["a connectNative that gives no port", () => undefined],
        ["a port without onMessage", () => ({})],
    ]) {
        test(`${name} logs nothing and the alarm still checks`, async () => {
            const { calls, listeners } = await loadAndSettle({ connect });
            assert.equal(calls.updates.length, 1);

            await listeners.alarm[0]();

            assert.equal(calls.sent.length, 2);
            assert.deepEqual(calls.logs, []);
        });
    }

    for (const [name, platform] of [
        ["iOS", async () => ({ os: "ios" })],
        ["a platform that cannot be read", rejected],
    ]) {
        test(`${name} opens no port, logs nothing and the alarm still checks`, async () => {
            const { calls, listeners } = await loadAndSettle({ platform });

            await listeners.alarm[0]();

            assert.equal(calls.connects.length, 0);
            assert.equal(calls.sent.length, 2);
            assert.deepEqual(calls.logs, []);
        });
    }

    test("a native request without an answer is dropped, and its late reply installs nothing", async () => {
        const replies = [];
        const { calls, listeners, timers } = loadWithHeldTimers({
            send: () => {
                const reply = Promise.withResolvers();
                replies.push(reply);
                return reply.promise;
            },
        });
        assert.equal(timers[0].delay, 20_000);

        timers[0].callback();
        await settle();
        assertRulesUntouched(calls);
        assertOneFixedError(calls);

        const next = listeners.alarm[0]();
        assert.equal(calls.sent.length, 2);
        replies[0].resolve(rulesReply([blockRule(1, "old.example")]));
        await settle();
        assertRulesUntouched(calls);

        replies[1].resolve(rulesReply([blockRule(1, "new.example")]));
        await next;
        assert.deepEqual(calls.updates.map((update) => update.addRules), [[blockRule(1, "new.example")]]);
    });

    test("a port that disconnects is not reopened and the alarm still checks", async () => {
        const { calls, listeners } = await loadAndSettle();

        listeners.disconnect.forEach((listener) => listener());
        await listeners.alarm[0]();

        assert.equal(calls.connects.length, 1);
        assert.equal(calls.sent.length, 2);
        assert.deepEqual(calls.logs, []);
    });

    for (const [name, create] of [
        ["no alarms API", null],
        ["an alarms.create that throws", thrown],
        ["an alarms.create that rejects", rejected],
    ]) {
        test(`${name} logs one fixed message and the refresh and the push still work`, async (context) => {
            const unhandled = collectUnhandledRejections(context);

            let asked = 0;
            const send = async () => rulesReply([blockRule((asked += 1))]);
            const { calls, listeners } = await loadAndSettle({ create, send });
            listeners.push[0]({});
            await settle();

            assert.equal(calls.sent.length, 2);
            assert.equal(calls.updates.length, 2);
            assert.deepEqual(calls.logs, [{ level: "error", args: [SCHEDULE_FAILURE_MESSAGE] }]);
            assert.deepEqual(unhandled, []);
        });
    }
});

describe("rules that are already installed", () => {
    const next = [blockRule(1, "ads.example"), blockRule(2, "tracker.example")];
    const applyOver = (installed) => loadAndSettle({ send: async () => rulesReply(next), installed });

    for (const [name, installed] of [
        ["in the same order", next],
        ["in another order", [next[1], next[0]]],
        [
            "with their resource types in another order",
            next.map((rule) => ({
                ...rule,
                condition: { ...rule.condition, resourceTypes: [...RESOURCE_TYPES].reverse() },
            })),
        ],
    ]) {
        test(`the same rules ${name} are not replaced`, async () => {
            const { calls } = await applyOver(installed);
            assert.equal(calls.gets, 1);
            assert.equal(calls.updates.length, 0);
            assert.deepEqual(reportsSent(calls), [report("installed")]);
            assert.deepEqual(calls.logs, []);
        });
    }

    for (const [name, change] of [
        ["another id", (rules) => (rules[1].id = 3)],
        ["another pattern", (rules) => (rules[1].condition.regexFilter = pattern("other.example"))],
        ["one rule fewer", (rules) => rules.pop()],
        ["one rule more", (rules) => rules.push(blockRule(3))],
        ["the same rule twice", (rules) => (rules[1] = blockRule(1, "ads.example"))],
        ["another priority", (rules) => (rules[1].priority = 2)],
        ["another action", (rules) => (rules[1].action.type = "allow")],
        ["no action", (rules) => delete rules[1].action],
        ["no condition", (rules) => delete rules[1].condition],
        ["no resource types", (rules) => delete rules[1].condition.resourceTypes],
        ["a resource type missing", (rules) => rules[1].condition.resourceTypes.pop()],
        ["a resource type more", (rules) => rules[1].condition.resourceTypes.push("csp_report")],
        ["a resource type swapped", (rules) => (rules[1].condition.resourceTypes[0] = "csp_report")],
    ]) {
        test(`installed rules with ${name} are replaced`, async () => {
            const installed = plain(next);
            change(installed);

            const { calls } = await applyOver(installed);

            assert.deepEqual(calls.updates, [{ removeRuleIds: installed.map((rule) => rule.id), addRules: next }]);
            assert.deepEqual(calls.logs, []);
        });
    }

    test("a later check with the same reply updates nothing", async () => {
        const { calls, listeners } = await loadAndSettle();

        await listeners.alarm[0]();

        assert.equal(calls.gets, 3);
        assert.equal(calls.updates.length, 1);
    });
});

describe("withdrawal", () => {
    test("the reply of a withdrawn policy clears the installed rules at the next check", async () => {
        const { calls, listeners, fake, store } = await loadAndSettle();
        assert.equal(store.rules.length, 1);
        fake.send = async () => WITHDRAWN_REPLY;

        await listeners.alarm[0]();
        await listeners.alarm[0]();

        assert.deepEqual(store.rules, []);
        assert.equal(calls.updates.length, 2);
        assert.deepEqual(calls.updates[1], { removeRuleIds: [1], addRules: [] });
        assert.deepEqual(reportsSent(calls), [
            report("installed"),
            report("installed", "withdrawn"),
            report("installed", "withdrawn"),
        ]);
        assert.deepEqual(calls.logs, []);
    });

    test("with nothing installed the reply of a withdrawn policy updates nothing", async () => {
        const { calls } = await loadAndSettle({ send: async () => WITHDRAWN_REPLY });
        assert.equal(calls.updates.length, 0);
        assert.deepEqual(reportsSent(calls), [report("installed", "withdrawn")]);
        assert.deepEqual(calls.logs, []);
    });
});

describe("install reports", () => {
    const next = [blockRule(1, "ads.example"), blockRule(2, "tracker.example")];
    const old = [blockRule(1, "old.example")];
    const send = async () => rulesReply(next);

    test("installed is reported only after the read-back of an update answers", async () => {
        const readBack = Promise.withResolvers();
        let reads = 0;
        const { calls } = await loadAndSettle({
            send,
            get: async (rules) => {
                reads += 1;
                if (reads === 2) {
                    await readBack.promise;
                }
                return rules;
            },
        });
        assert.equal(calls.updates.length, 1);
        assert.deepEqual(calls.reports, []);

        readBack.resolve();
        await settle();

        assert.deepEqual(reportsSent(calls), [report("installed")]);
        assert.deepEqual(calls.logs, []);
    });

    for (const policy of ["1", "9223372036854775807"]) {
        test(`the message is two strings and echoes the policy ${policy} as text`, async () => {
            const { calls } = await loadAndSettle({ send: async () => rulesReply(next, policy) });

            assert.equal(calls.reports.length, 1);
            const [application, message, ...rest] = calls.reports[0];
            assert.equal(application, "application.id");
            assert.equal(rest.length, 0);
            assert.deepEqual(Object.keys(message).sort(), ["policy", "report"]);
            assert.equal(message.report, "installed");
            assert.equal(message.policy, policy);
        });
    }

    const unheld = [
        ["the old rules", { commit: (rules) => rules }],
        ["only a part of the new rules", { commit: (rules, { addRules }) => addRules.slice(0, 1) }],
        ["the old rules next to the new ones", { commit: (rules, { addRules }) => [...rules, ...addRules] }],
        [
            "nothing, because it rejects",
            {
                get: async (rules) => {
                    if (rules[0]?.condition.regexFilter !== old[0].condition.regexFilter) {
                        throw new Error("blocked.example could not be read");
                    }
                    return rules;
                },
            },
        ],
    ];
    for (const [name, overrides] of unheld) {
        test(`failed is reported when the read-back shows ${name}`, async (context) => {
            const unhandled = collectUnhandledRejections(context);

            const { calls } = await loadAndSettle({ send, installed: old, ...overrides });

            assert.equal(calls.gets, 2);
            assert.equal(calls.updates.length, 1);
            assert.deepEqual(reportsSent(calls), [report("failed")]);
            assertOneFixedError(calls);
            assert.deepEqual(unhandled, []);
        });
    }

    test("a withdrawal that Safari does not take is reported as failed", async () => {
        const { calls } = await loadAndSettle({
            send: async () => WITHDRAWN_REPLY,
            installed: old,
            commit: (rules) => rules,
        });

        assert.deepEqual(reportsSent(calls), [report("failed", "withdrawn")]);
        assertOneFixedError(calls);
    });

    test("the next check after a failed install tries again and reports installed", async () => {
        const { calls, listeners, fake, store } = await loadAndSettle({ send, commit: (rules) => rules });
        fake.commit = (rules, { addRules }) => addRules;

        await listeners.alarm[0]();

        assert.deepEqual(store.rules, next);
        assert.deepEqual(reportsSent(calls), [report("failed"), report("installed")]);
        assertOneFixedError(calls);
    });
});

describe("a report that fails changes nothing else", () => {
    const failures = [
        ["rejects", () => Promise.reject(new Error("blocked.example could not be handled"))],
        [
            "throws",
            () => {
                throw new Error("blocked.example could not be handled");
            },
        ],
    ];
    for (const [name, failing] of failures) {
        test(`a report that ${name} logs one fixed message, keeps the rules and the next check works`, async (context) => {
            const unhandled = collectUnhandledRejections(context);
            const { calls, listeners, fake, store } = await loadAndSettle({ report: failing });

            assert.deepEqual(store.rules, [blockRule(1)]);
            assert.equal(calls.updates.length, 1);
            assert.deepEqual(calls.logs, [{ level: "error", args: [REPORT_FAILURE_MESSAGE] }]);

            fake.send = async () => rulesReply([blockRule(2)]);
            fake.report = async () => '{"status":"received"}';
            await listeners.alarm[0]();

            assert.deepEqual(store.rules, [blockRule(2)]);
            assert.equal(calls.reports.length, 2);
            assert.equal(calls.logs.length, 1);
            assert.deepEqual(unhandled, []);
        });
    }

    test("a rejected report of a failed install logs both fixed messages", async () => {
        const { calls } = await loadAndSettle({
            commit: (rules) => rules,
            report: () => Promise.reject(new Error("unavailable")),
        });

        assert.deepEqual(calls.logs, [
            { level: "error", args: [REPORT_FAILURE_MESSAGE] },
            { level: "error", args: [FAILURE_MESSAGE] },
        ]);
    });

    for (const [name, settleLate] of [
        ["answers", (reply) => reply.resolve('{"status":"received"}')],
        ["rejects", (reply) => reply.reject(new Error("blocked.example could not be handled"))],
    ]) {
        test(`a report that hangs is dropped after 20 s, and it ${name} late without effect`, async (context) => {
            const unhandled = collectUnhandledRejections(context);
            const late = Promise.withResolvers();
            const { calls, listeners, fake, store, timers } = loadWithHeldTimers({ report: () => late.promise });
            await settle();
            assert.equal(timers.at(-1).delay, 20_000);
            assert.deepEqual(calls.logs, []);

            timers.at(-1).callback();
            await settle();
            settleLate(late);
            await settle();

            assert.deepEqual(store.rules, [blockRule(1)]);
            assert.deepEqual(calls.logs, [{ level: "error", args: [REPORT_FAILURE_MESSAGE] }]);
            assert.deepEqual(unhandled, []);

            fake.report = async () => '{"status":"received"}';
            await listeners.alarm[0]();
            assert.equal(calls.sent.length, 2);
            assert.equal(calls.reports.length, 2);
        });
    }

    test("pushes during a hung report give exactly one more run, after the report is dropped", async () => {
        const { calls, listeners, fake, timers } = loadWithHeldTimers({ report: () => new Promise(() => {}) });
        await settle();
        assert.equal(calls.reports.length, 1);
        const hungTimer = timers.at(-1);

        listeners.push[0]({});
        listeners.push[0]({});
        await settle();
        assert.equal(calls.sent.length, 1);

        fake.report = async () => '{"status":"received"}';
        hungTimer.callback();
        await settle();

        assert.equal(calls.sent.length, 2);
        assert.equal(calls.reports.length, 2);
    });

    test("the next run asks only after the report of the run before is answered", async () => {
        const first = Promise.withResolvers();
        const { calls, listeners, replies } = loadWithPendingReplies({ report: () => first.promise });
        await settle();

        listeners.push[0]({});
        replies[0].resolve(rulesReply([blockRule(1)]));
        await settle();
        assert.equal(calls.reports.length, 1);
        assert.equal(calls.sent.length, 1);

        first.resolve('{"status":"received"}');
        await settle();
        assert.equal(calls.sent.length, 2);
    });
});

describe("what leaves the script", () => {
    const HOST = "secret.example";
    const REVISION = "4242424242";
    const rejected = () => Promise.reject(new Error(`${HOST} ${REVISION} could not be handled`));
    const send = async () => rulesReply([blockRule(1, HOST)], REVISION);

    for (const [name, overrides] of [
        ["an install", {}],
        ["a refused reply", { send: async () => rulesReply([blockRule(0, HOST)], REVISION) }],
        ["a refused policy", { send: async () => rulesReply([blockRule(1, HOST)], `0${REVISION}`) }],
        ["a rejected request", { send: rejected }],
        ["a rejected read", { get: rejected }],
        ["a rejected update", { update: rejected }],
        ["an update that Safari does not take", { commit: (rules) => rules }],
        ["a rejected report", { report: rejected }],
    ]) {
        test(`${name} logs only fixed messages and reports no host`, async () => {
            const { calls } = await loadAndSettle({ send, ...overrides });

            for (const { args } of calls.logs) {
                assert.equal(args.length, 1);
                assert.ok([FAILURE_MESSAGE, REPORT_FAILURE_MESSAGE].includes(args[0]), "a log is not a fixed message");
            }
            assert.ok(!JSON.stringify(reportsSent(calls)).includes("secret"), "a report names a host");
        });
    }
});

describe("manifest", () => {
    const manifest = JSON.parse(readFileSync(new URL("manifest.json", RESOURCES), "utf8"));

    test("requests exactly the rule, native messaging and alarm permissions", () => {
        assert.deepEqual([...manifest.permissions].sort(), ["alarms", "declarativeNetRequest", "nativeMessaging"]);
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
