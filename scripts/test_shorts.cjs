// Execute the same WebKit script with synthetic responses and no network or cookies.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const swift = fs.readFileSync("Tuba/YouTubeHomeSession.swift", "utf8");
const script = swift.split('private static let readHome = """')[1].split('"""')[0];
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const read = new AsyncFunction("window", "document", "location", "fetch", "cursor",
                               "expected", "browseId", "shorts", "firstShortOnly", script);
const config = {LOGGED_IN: true, CHANNEL_ID: "owner", INNERTUBE_CONTEXT: {client: {}}};
const page = {
    ytcfg: {get: key => config[key]},
    ytInitialData: {contents: [{videoRenderer: {videoId: "aaaaaaaaaaa", title: "Long"}}]}
};
const responses = {
    guide: {items: [{navigationEndpoint: {reelWatchEndpoint: {params: "seedless"}}}]},
    "reel/reel_item_watch": {
        playerResponse: {
            playabilityStatus: {status: "OK"},
            videoDetails: {videoId: "ccccccccccc", title: "First"},
            streamingData: {url: "never-return-this"}
        },
        sequenceContinuation: "start"
    },
    "reel/reel_watch_sequence": {
        entries: [
            {command: {reelWatchEndpoint: {videoId: "bbbbbbbbbbb"}}},
            {isAd: true, command: {reelWatchEndpoint: {videoId: "ddddddddddd"}}}
        ],
        continuationEndpoint: {continuationCommand: {token: "next"}}
    },
    browse: {contents: [{videoRenderer: {videoId: "xxxxxxxxxxx", title: "Extra"}}]}
};
const requests = [];
async function fetchFixture(url, req) {
    const route = url.split("?")[0].replace("/youtubei/v1/", "");
    requests.push({route, body: JSON.parse(req.body), credentials: req.credentials});
    return {ok: true, status: 200, json: async () => responses[route]};
}
const call = (cursor = "", shorts = true, expected = "owner", firstOnly = false) =>
    read(page, {cookie: "", readyState: "complete"}, {origin: "https://www.youtube.com", pathname: "/"},
         fetchFixture, cursor, expected, "", shorts, firstOnly);

async function test() {
    assert.equal(await call("", true, "wrong"), "wrong-account");
    assert.equal(requests.length, 0);
    const first = await call();
    assert(!first.includes("never-return-this"));
    const items = JSON.parse(first).contents;
    assert.deepEqual(items.slice(0, -1).map(i => i.reelItemRenderer.videoId), ["ccccccccccc", "bbbbbbbbbbb"]);
    assert.equal(items.at(-1).continuationItemRenderer.continuationEndpoint.continuationCommand.token, "next");
    assert.equal(requests[2].body.sequenceParams, "start");
    await call("next");
    assert.equal(requests.length, 4);
    assert.equal(requests[3].body.sequenceParams, "next");
    assert.equal(JSON.parse(await call("", false)).contents[0].videoRenderer.title, "Long");
    await call("browse-next", false);
    assert.equal(requests[4].body.continuation, "browse-next");
    assert(requests.every(request => request.credentials === "same-origin"));
    requests.length = 0;
    const seed = JSON.parse(await call("", true, "owner", true)).contents;
    assert.deepEqual(requests.map(r => r.route), ["guide", "reel/reel_item_watch"]);
    assert.equal(seed[0].reelItemRenderer.title, "First");
    assert.equal(seed[1].continuationItemRenderer.continuationEndpoint.continuationCommand.token, "start");
    const rest = JSON.parse(await call("start", true, "owner", true)).contents;
    assert.equal(rest[0].reelItemRenderer.videoId, "bbbbbbbbbbb");
    assert.equal(requests[2].body.sequenceParams, "start");
    responses["reel/reel_item_watch"].playerResponse.videoDetails.isPrivate = true;
    assert.equal(JSON.parse(await call("", true, "owner", true)).contents[0].reelItemRenderer.videoId, "bbbbbbbbbbb");
    responses.guide = {};
    assert.equal(await call(), "unavailable");
    responses.guide = {responseContext: {mainAppWebResponseContext: {loggedOut: true}}};
    assert.equal(await call(), "signed-out");
}
test().catch(error => { console.error(error); process.exitCode = 1; });
