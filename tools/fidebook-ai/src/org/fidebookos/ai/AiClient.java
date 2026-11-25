package org.fidebookos.ai;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.ConnectException;
import java.net.SocketTimeoutException;
import java.net.URI;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLException;

final class AiClient {
    private static final String CHAT_PATH = "/chat/completions";
    private static final String MODELS_PATH = "/models";

    private static final class Failure extends IOException {
        Failure(String message) { super(message); }
    }

    static final class Model {
        final String id;
        final String name;

        Model(String id, String name) {
            this.id = id;
            this.name = name;
        }

        @Override public String toString() {
            return name.isEmpty() || name.equals(id) ? id : name + " · " + id;
        }
    }

    static final class Answer {
        final String text;
        final boolean truncated;

        Answer(String text, boolean truncated) {
            this.text = text;
            this.truncated = truncated;
        }
    }

    static URI completionUri(String endpoint) {
        URI uri = URI.create(endpoint.trim());
        if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null
                || uri.getRawQuery() != null || uri.getRawUserInfo() != null
                || uri.getRawFragment() != null || uri.getPort() > 65535 || uri.getPort() == 0) {
            throw new IllegalArgumentException("Enter an HTTPS API base URL without a query or credentials.");
        }
        String base = uri.toASCIIString().replaceAll("/+$", "");
        if (uri.getRawPath().endsWith(MODELS_PATH) || base.endsWith(MODELS_PATH)) {
            base = base.substring(0, base.length() - MODELS_PATH.length());
        }
        return URI.create(base.endsWith(CHAT_PATH) ? base : base + CHAT_PATH);
    }

    static URI modelsUri(URI completion) {
        String path = completion.toASCIIString();
        return URI.create(path.substring(0, path.length() - CHAT_PATH.length()) + MODELS_PATH);
    }

    static String modelId(String input) {
        String id = input.trim();
        if (id.isEmpty() || id.length() > 1024 || id.codePoints().anyMatch(c ->
                Character.isWhitespace(c) || Character.isSpaceChar(c) || Character.isISOControl(c))) {
            throw new IllegalArgumentException("Enter the exact model ID, without spaces.");
        }
        return id;
    }

    static String apiKey(String input) {
        String key = input.trim();
        if (key.codePoints().anyMatch(c -> c < 33 || c > 126)) {
            throw new IllegalArgumentException("Enter the API key as one line without spaces.");
        }
        return key;
    }

    static List<Model> listModels(URI completion, String token) throws IOException {
        JSONObject response = request(modelsUri(completion), token, null);
        JSONArray data = response.optJSONArray("data");
        if (data == null) throw new Failure("The model list uses an unsupported format. Enter the model ID manually.");
        Map<String, Model> models = new LinkedHashMap<>();
        for (int i = 0; i < data.length(); i++) {
            JSONObject entry = data.optJSONObject(i);
            if (entry == null || !(entry.opt("id") instanceof String)) continue;
            String id;
            try {
                id = modelId(entry.getString("id"));
            } catch (JSONException | IllegalArgumentException invalid) {
                continue;
            }
            JSONObject architecture = entry.optJSONObject("architecture");
            if (architecture != null && (!containsIfKnown(architecture.optJSONArray("input_modalities"), "text")
                    || !containsIfKnown(architecture.optJSONArray("output_modalities"), "text"))) continue;
            if (!containsIfKnown(entry.optJSONArray("endpoints"), "/api/v1/chat/completions")
                    && !containsIfKnown(entry.optJSONArray("endpoints"), CHAT_PATH)
                    && !containsIfKnown(entry.optJSONArray("endpoints"), "/v1/chat/completions")) continue;
            String name = entry.opt("name") instanceof String ? entry.optString("name") : "";
            models.putIfAbsent(id, new Model(id, name));
        }
        if (models.isEmpty()) throw new Failure("The provider listed no usable models. Enter the model ID manually.");
        return new ArrayList<>(models.values());
    }

    private static boolean containsIfKnown(JSONArray values, String expected) {
        if (values == null) return true;
        for (int i = 0; i < values.length(); i++) if (expected.equals(values.optString(i))) return true;
        return false;
    }

    static Answer complete(URI endpoint, String token, String model, JSONArray messages) throws IOException {
        byte[] body;
        try {
            body = new JSONObject().put("model", modelId(model)).put("messages", messages)
                    .put("stream", false).toString().getBytes(StandardCharsets.UTF_8);
        } catch (JSONException invalid) {
            throw new Failure("The prompt could not be encoded. Edit the text and try again.");
        }
        JSONObject response = request(endpoint, token, body);
        JSONArray choices = response.optJSONArray("choices");
        JSONObject choice = choices == null ? null : choices.optJSONObject(0);
        if (choice == null) throw new Failure("The provider returned no chat completion for this model.");
        String finish = choice.optString("finish_reason");
        if ("content_filter".equals(finish)) throw new Failure("The provider filtered the response.");
        JSONObject message = choice.optJSONObject("message");
        if (message == null) throw new Failure("The provider returned an unsupported chat response.");
        Object raw = message.opt("content");
        String answer = raw instanceof String ? (String) raw : "";
        if (raw instanceof JSONArray) {
            JSONArray parts = (JSONArray) raw;
            StringBuilder text = new StringBuilder();
            for (int i = 0; i < parts.length(); i++) {
                JSONObject part = parts.optJSONObject(i);
                if (part != null && part.opt("text") instanceof String) text.append(part.optString("text"));
            }
            answer = text.toString();
        }
        if (answer.trim().isEmpty()) {
            if (message.opt("refusal") instanceof String && !message.optString("refusal").isEmpty()) {
                throw new Failure("The model declined to answer this prompt.");
            }
            if ("length".equals(finish)) throw new Failure("The model ran out of output space. Try a shorter prompt.");
            throw new Failure("The model returned no text. Choose a text chat model and try again.");
        }
        return new Answer(answer, "length".equals(finish));
    }

    private static JSONObject request(URI endpoint, String token, byte[] body) throws IOException {
        boolean listing = body == null;
        HttpsURLConnection connection = (HttpsURLConnection) endpoint.toURL().openConnection();
        try {
            connection.setRequestMethod(listing ? "GET" : "POST");
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout(15_000);
            connection.setReadTimeout(listing ? 20_000 : 60_000);
            connection.setRequestProperty("Authorization", "Bearer " + apiKey(token));
            connection.setRequestProperty("Accept", "application/json");
            if (!listing) {
                connection.setRequestProperty("Content-Type", "application/json");
                connection.setDoOutput(true);
                connection.setFixedLengthStreamingMode(body.length);
                try (OutputStream output = connection.getOutputStream()) { output.write(body); }
            }
            int status = connection.getResponseCode();
            if (status < 200 || status >= 300) throw new Failure(statusMessage(status, listing));
            try (InputStream input = connection.getInputStream()) {
                JSONObject payload = new JSONObject(readJson(input, listing ? 8_000_000 : 2_000_000));
                JSONObject error = payload.optJSONObject("error");
                if (error != null) {
                    int code = error.optInt("code", 0);
                    if (code >= 300 && code <= 599) throw new Failure(statusMessage(code, listing));
                    throw new Failure("The provider reported an error. Check the model ID and your account.");
                }
                return payload;
            } catch (JSONException invalid) {
                throw new Failure("The endpoint returned invalid JSON. Check the API base URL.");
            }
        } finally {
            connection.disconnect();
        }
    }

    private static String readJson(InputStream input, int maximum) throws IOException {
        long start = System.nanoTime();
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        byte[] chunk = new byte[8192];
        for (int read; (read = input.read(chunk)) != -1;) {
            if (bytes.size() + read > maximum) throw new Failure("The provider response is too large.");
            if (System.nanoTime() - start > 60_000_000_000L) throw new SocketTimeoutException();
            bytes.write(chunk, 0, read);
        }
        return bytes.toString("UTF-8");
    }

    static String statusMessage(int status, boolean listing) {
        if (status >= 300 && status < 400) return "The provider redirected the request. Enter its final HTTPS API URL.";
        switch (status) {
            case 400: return listing ? "The provider rejected model discovery. Enter the model ID manually."
                    : "The provider rejected the chat request. Check the model ID or try a shorter prompt.";
            case 401: return "The API key was rejected (HTTP 401). Check or replace it.";
            case 402: return "The provider requires credits or billing (HTTP 402).";
            case 403: return "This key lacks permission for the requested operation (HTTP 403).";
            case 404: return listing ? "Model discovery is unavailable at this URL (HTTP 404). Enter a model ID manually."
                    : "The model or chat endpoint was not found (HTTP 404). Check both in API connection.";
            case 405: return listing ? "This endpoint does not list models (HTTP 405). Enter a model ID manually."
                    : "This URL does not accept chat requests (HTTP 405). Check the API base URL.";
            case 413: return "The request is too large. Start a new session or shorten the prompt.";
            case 422: return "This model rejected the request. Choose a text chat model or shorten the prompt.";
            case 429: return "The provider rate limit or quota was reached (HTTP 429).";
            default: return status >= 500 ? "The provider is temporarily unavailable (HTTP " + status + ")."
                    : "The provider returned HTTP " + status + ". Check the API connection.";
        }
    }

    static String describe(Exception error) {
        if (error instanceof Failure) return error.getMessage();
        if (error instanceof SocketTimeoutException) return "The provider timed out. Try again.";
        if (error instanceof UnknownHostException) return "The provider hostname could not be resolved.";
        if (error instanceof SSLException) return "HTTPS verification failed. Check the hostname, certificate, and device clock.";
        if (error instanceof ConnectException) return "Could not connect to the provider. Check the URL and your network.";
        return "The connection failed. Check your network and the API base URL.";
    }
}
