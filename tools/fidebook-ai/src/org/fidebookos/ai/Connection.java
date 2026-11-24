package org.fidebookos.ai;

import java.net.URI;

/**
 * Endpoint/model/key validation and provider error text. Deliberately free of
 * Android and org.json so tools/fidebook-ai/test.sh can exercise it on a JDK.
 */
final class Connection {
    static final int MAX_MODEL = 128;
    static final int MAX_KEY = 4_096;
    private static final int MAX_DETAIL = 200;

    private Connection() {}

    static URI completionUri(String endpoint) {
        String raw = endpoint == null ? "" : endpoint.trim();
        if (raw.isEmpty()) throw new IllegalArgumentException("Enter an HTTPS API base URL.");
        if (raw.indexOf('#') >= 0) {
            throw new IllegalArgumentException("Remove the #fragment from the API base URL.");
        }
        String baseRaw = raw;
        String query = null;
        int mark = raw.indexOf('?');
        if (mark >= 0) {
            baseRaw = raw.substring(0, mark);
            query = raw.substring(mark + 1);
        }
        URI uri;
        try {
            uri = URI.create(baseRaw);
        } catch (IllegalArgumentException malformed) {
            throw new IllegalArgumentException("The API base URL is not a valid URI.");
        }
        if (!"https".equalsIgnoreCase(uri.getScheme())) {
            throw new IllegalArgumentException("The API base URL must start with https://.");
        }
        if (uri.getHost() == null || uri.getHost().isEmpty()) {
            throw new IllegalArgumentException("The API base URL needs a host name.");
        }
        if (uri.getRawUserInfo() != null) {
            throw new IllegalArgumentException("Remove user:password@ from the API base URL.");
        }
        String base = uri.toASCIIString().replaceAll("/+$", "");
        if (base.isEmpty()) throw new IllegalArgumentException("Enter an HTTPS API base URL.");
        String full = base.endsWith("/chat/completions") ? base : base + "/chat/completions";
        return URI.create(query == null || query.isEmpty() ? full : full + "?" + query);
    }

    static String modelId(String raw) {
        String model = raw == null ? "" : raw.trim();
        if (model.isEmpty()) throw new IllegalArgumentException("Enter the provider's model ID.");
        if (model.length() > MAX_MODEL) {
            throw new IllegalArgumentException("The model ID is longer than " + MAX_MODEL + " characters.");
        }
        for (int i = 0; i < model.length(); i++) {
            char c = model.charAt(i);
            if (c <= 0x20 || c == 0x7F) {
                throw new IllegalArgumentException("The model ID must not contain spaces or control characters.");
            }
        }
        return model;
    }

    static String apiKey(String raw, boolean required) {
        String token = raw == null ? "" : raw.trim();
        if (token.isEmpty()) {
            if (required) throw new IllegalArgumentException("Enter an API key for this endpoint.");
            return "";
        }
        if (token.length() > MAX_KEY) {
            throw new IllegalArgumentException("The API key is longer than " + MAX_KEY + " characters.");
        }
        for (int i = 0; i < token.length(); i++) {
            char c = token.charAt(i);
            if (c <= 0x20 || c == 0x7F) {
                throw new IllegalArgumentException("The API key must be one line without spaces.");
            }
        }
        return token;
    }

    /** Friendly text for a non-2xx HTTP status, including a provider detail when present. */
    static String describeHttp(int status, String body) {
        String detail = providerDetail(body);
        String plus = detail.isEmpty() ? "" : " Provider says: " + detail;
        switch (status) {
            case 400:
                return "The provider rejected the request (HTTP 400). Check the model ID and that the base URL is the API root." + plus;
            case 401:
                return "The provider rejected the API key (HTTP 401). Check the key." + plus;
            case 403:
                return "The key is valid but cannot use this model (HTTP 403)." + plus;
            case 404:
                return "The API path was not found (HTTP 404). The base URL usually ends in /v1." + plus;
            case 405:
                return "The endpoint does not accept chat completions (HTTP 405). Use the provider's OpenAI-compatible base URL." + plus;
            case 301: case 302: case 307: case 308:
                return "The provider redirected (HTTP " + status + "). Use the final API base URL." + plus;
            case 408:
                return "The provider timed out waiting for the request (HTTP 408). Try again.";
            case 413:
                return "The request is too large (HTTP 413).";
            case 415:
                return "The provider does not accept JSON here (HTTP 415). Check the base URL." + plus;
            case 422:
                return "The provider could not process the model or messages (HTTP 422)." + plus;
            case 429:
                return "The provider rate limit or quota was reached (HTTP 429). Try again later." + plus;
            default:
                if (status >= 500) return "The provider had a server error (HTTP " + status + "). Try again." + plus;
                return "The provider returned HTTP " + status + "." + plus;
        }
    }

    /**
     * Pull a short printable message out of a JSON or text error body. Handles
     * OpenAI (`error.message`), a bare `message`, and plain text.
     */
    static String providerDetail(String body) {
        if (body == null) return "";
        String text = body.trim();
        if (text.isEmpty()) return "";
        String message = quotedValue(text, "\"message\"");
        if (message.isEmpty()) message = quotedValue(text, "\"error\"");
        if (message.isEmpty()) message = text;
        message = unescape(message).replaceAll("\\s+", " ").trim();
        if (message.startsWith("{") || message.startsWith("[")) return "";
        if (message.length() > MAX_DETAIL) message = message.substring(0, MAX_DETAIL).trim() + "…";
        return message;
    }

    private static String quotedValue(String text, String key) {
        int at = text.indexOf(key);
        if (at < 0) return "";
        int colon = text.indexOf(':', at + key.length());
        if (colon < 0) return "";
        int open = text.indexOf('"', colon + 1);
        if (open < 0) return "";
        StringBuilder out = new StringBuilder();
        boolean escaped = false;
        for (int i = open + 1; i < text.length(); i++) {
            char c = text.charAt(i);
            if (escaped) {
                out.append('\\').append(c);
                escaped = false;
            } else if (c == '\\') {
                escaped = true;
            } else if (c == '"') {
                return out.toString();
            } else {
                out.append(c);
            }
        }
        return "";
    }

    private static String unescape(String value) {
        StringBuilder out = new StringBuilder(value.length());
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if (c == '\\' && i + 1 < value.length()) {
                char next = value.charAt(++i);
                switch (next) {
                    case 'n': case 'r': case 't': out.append(' '); break;
                    case 'u':
                        if (i + 4 < value.length()) {
                            try {
                                out.append((char) Integer.parseInt(value.substring(i + 1, i + 5), 16));
                                i += 4;
                            } catch (NumberFormatException keep) {
                                out.append('u');
                            }
                        } else {
                            out.append('u');
                        }
                        break;
                    default: out.append(next);
                }
            } else {
                out.append(c);
            }
        }
        return out.toString();
    }
}

