package org.fidebookos.ai;

/** Host-side checks for the Android-free connection rules. Run: sh tools/fidebook-ai/test.sh */
public final class ConnectionTest {
    private static int passed;

    public static void main(String[] args) {
        uris();
        models();
        keys();
        statuses();
        details();
        System.out.println("CONNECTION_TEST_PASS " + passed + " checks");
    }

    private static void uris() {
        eq("base URL", "https://api.example.com/v1/chat/completions",
                Connection.completionUri("https://api.example.com/v1").toString());
        eq("trailing slashes", "https://api.example.com/v1/chat/completions",
                Connection.completionUri("  https://api.example.com/v1///  ").toString());
        eq("completion path kept", "https://api.example.com/v1/chat/completions",
                Connection.completionUri("https://api.example.com/v1/chat/completions").toString());
        eq("port kept", "https://localhost:8443/v1/chat/completions",
                Connection.completionUri("https://localhost:8443/v1").toString());
        eq("pathless host", "https://api.example.com/chat/completions",
                Connection.completionUri("https://api.example.com").toString());
        eq("query preserved", "https://api.example.com/v1/chat/completions?api-version=2024-10-21",
                Connection.completionUri("https://api.example.com/v1?api-version=2024-10-21").toString());
        eq("completion query preserved", "https://azure.example/openai/chat/completions?api-version=1",
                Connection.completionUri("https://azure.example/openai/chat/completions?api-version=1").toString());
        eq("upper scheme", "HTTPS://api.example.com/v1/chat/completions",
                Connection.completionUri("HTTPS://api.example.com/v1").toString());
        rejects("empty URL", () -> Connection.completionUri(null));
        rejects("blank URL", () -> Connection.completionUri("   "));
        rejects("http URL", () -> Connection.completionUri("http://api.example.com/v1"));
        rejects("missing scheme", () -> Connection.completionUri("api.example.com/v1"));
        rejects("missing host", () -> Connection.completionUri("https:///v1"));
        rejects("empty query host", () -> Connection.completionUri("https://?api-version=1"));
        rejects("user info", () -> Connection.completionUri("https://me:secret@api.example.com/v1"));
        rejects("fragment", () -> Connection.completionUri("https://api.example.com/v1#x"));
    }

    private static void models() {
        eq("trimmed model", "gpt-4o-mini", Connection.modelId("  gpt-4o-mini  "));
        eq("provider path model", "meta/llama-3.1:8b", Connection.modelId("meta/llama-3.1:8b"));
        eq("at most 128", repeat('m', Connection.MAX_MODEL),
                Connection.modelId(repeat('m', Connection.MAX_MODEL)));
        rejects("null model", () -> Connection.modelId(null));
        rejects("blank model", () -> Connection.modelId(" \t "));
        rejects("model space", () -> Connection.modelId("gpt 4o"));
        rejects("model newline", () -> Connection.modelId("gpt\n4o"));
        rejects("model too long", () -> Connection.modelId(repeat('m', Connection.MAX_MODEL + 1)));
    }

    private static void keys() {
        eq("trimmed key", "sk-abc_123.xyz", Connection.apiKey("  sk-abc_123.xyz  ", true));
        eq("optional empty", "", Connection.apiKey("   ", false));
        eq("key at most 4096", repeat('k', Connection.MAX_KEY),
                Connection.apiKey(repeat('k', Connection.MAX_KEY), true));
        rejects("required empty", () -> Connection.apiKey(null, true));
        rejects("key space", () -> Connection.apiKey("sk abc", true));
        rejects("key newline", () -> Connection.apiKey("sk\nabc", true));
        rejects("key too long", () -> Connection.apiKey(repeat('k', Connection.MAX_KEY + 1), true));
    }

    private static void statuses() {
        has("400 model", "HTTP 400", Connection.describeHttp(400, ""));
        has("400 detail", "Provider says: bad model", Connection.describeHttp(400,
                "{\"error\":{\"message\":\"bad model\"}}"));
        has("401 key", "API key", Connection.describeHttp(401, ""));
        has("401 detail", "Incorrect API key", Connection.describeHttp(401,
                "{\"error\":{\"message\":\"Incorrect API key provided\"}}"));
        has("403 model", "model", Connection.describeHttp(403, ""));
        has("404 /v1", "/v1", Connection.describeHttp(404, ""));
        has("405 compatibility", "OpenAI-compatible", Connection.describeHttp(405, ""));
        has("301 redirect", "final API base URL", Connection.describeHttp(301, ""));
        has("308 redirect", "redirected", Connection.describeHttp(308, ""));
        has("408 timeout", "timed out", Connection.describeHttp(408, ""));
        has("413 size", "too large", Connection.describeHttp(413, ""));
        has("415 JSON", "JSON", Connection.describeHttp(415, ""));
        has("422 model", "HTTP 422", Connection.describeHttp(422, ""));
        has("429 quota", "quota", Connection.describeHttp(429, "{\"message\":\"slow down\"}"));
        has("500 server", "server error", Connection.describeHttp(500, ""));
        has("599 server", "HTTP 599", Connection.describeHttp(599, ""));
        has("418 generic", "HTTP 418", Connection.describeHttp(418, null));
    }


    private static void details() {
        eq("null detail", "", Connection.providerDetail(null));
        eq("blank detail", "", Connection.providerDetail("  "));
        eq("error.message", "Incorrect API key provided",
                Connection.providerDetail("{\"error\":{\"message\":\"Incorrect API key provided\"}}"));
        eq("bare message", "model not found",
                Connection.providerDetail("{\"message\":\"model not found\"}"));
        eq("plain text", "upstream unavailable", Connection.providerDetail("upstream unavailable"));
        eq("escapes", "A \"quoted\" key line",
                Connection.providerDetail("A \\\"quoted\\\" key\\nline"));
        eq("structured only", "", Connection.providerDetail("{\"code\":7}"));
        String longDetail = Connection.providerDetail(repeat('x', 500));
        if (longDetail.length() > 201) throw new AssertionError("detail not capped: " + longDetail.length());
        if (!longDetail.endsWith("…")) throw new AssertionError("capped detail lost ellipsis");
        passed++;
    }

    private static String repeat(char c, int count) {
        StringBuilder out = new StringBuilder(count);
        for (int i = 0; i < count; i++) out.append(c);
        return out.toString();
    }

    private static void eq(String name, String expected, String actual) {
        if (!expected.equals(actual)) {
            throw new AssertionError(name + ": expected [" + expected + "] got [" + actual + "]");
        }
        passed++;
    }

    private static void has(String name, String needle, String actual) {
        if (!actual.contains(needle)) {
            throw new AssertionError(name + ": [" + actual + "] does not contain [" + needle + "]");
        }
        passed++;
    }

    private static void rejects(String name, Runnable action) {
        try {
            action.run();
        } catch (IllegalArgumentException expected) {
            passed++;
            return;
        }
        throw new AssertionError(name + ": was accepted");
    }
}

