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
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLException;

final class AiClient {
    private static final int MAX_RESPONSE = 2_000_000;

    static URI completionUri(String endpoint) {
        return Connection.completionUri(endpoint);
    }

    static String complete(URI endpoint, String token, String model, JSONArray messages) throws IOException {
        return request(endpoint, token, model, messages, 60_000, 0);
    }

    /** Small round trip used by the connection test; the error text is user facing. */
    static String probe(URI endpoint, String token, String model) throws IOException {
        JSONArray messages = new JSONArray();
        messages.put(message("user", "Reply with exactly: OK"));
        return request(endpoint, token, model, messages, 30_000, 16);
    }

    private static JSONObject message(String role, String content) {
        try {
            return new JSONObject().put("role", role).put("content", content);
        } catch (JSONException impossible) {
            throw new IllegalStateException(impossible);
        }
    }

    private static String request(URI endpoint, String token, String model, JSONArray messages,
                                  int readTimeout, int maxTokens) throws IOException {
        byte[] body;
        try {
            JSONObject json = new JSONObject().put("model", model).put("messages", messages)
                    .put("stream", false);
            if (maxTokens > 0) json.put("max_tokens", maxTokens).put("temperature", 0);
            body = json.toString().getBytes(StandardCharsets.UTF_8);
        } catch (JSONException invalid) {
            throw new IOException("The request could not be encoded as JSON.");
        }
        HttpsURLConnection connection = null;
        try {
            connection = (HttpsURLConnection) endpoint.toURL().openConnection();
            connection.setRequestMethod("POST");
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout(15_000);
            connection.setReadTimeout(readTimeout);
            connection.setRequestProperty("Authorization", "Bearer " + token);
            connection.setRequestProperty("api-key", token);
            connection.setRequestProperty("Content-Type", "application/json");
            connection.setRequestProperty("Accept", "application/json");
            connection.setDoOutput(true);
            connection.setFixedLengthStreamingMode(body.length);
            try (OutputStream output = connection.getOutputStream()) {
                output.write(body);
            }
            int status = connection.getResponseCode();
            InputStream stream = status >= 400 ? connection.getErrorStream() : connection.getInputStream();
            String payload = read(stream);
            if (status < 200 || status >= 300) throw new ApiException(Connection.describeHttp(status, payload));
            try {
                String answer = new JSONObject(payload).getJSONArray("choices").getJSONObject(0)
                        .getJSONObject("message").getString("content");
                if (answer.trim().isEmpty() || answer.equals("null")) {
                    throw new ApiException("The model answered without text (a tool call or empty content).");
                }
                return answer;
            } catch (JSONException incompatible) {
                throw new ApiException("The provider answered, but not with OpenAI-compatible JSON. Check the base URL.");
            }
        } catch (ApiException known) {
            throw known;
        } catch (UnknownHostException unresolved) {
            throw new ApiException("The API host could not be resolved. Check the URL and Wi-Fi.");
        } catch (ConnectException refused) {
            throw new ApiException("Could not connect to the API host. Check the URL and connection.");
        } catch (SocketTimeoutException slow) {
            throw new ApiException("The provider did not answer in time. Try again.");
        } catch (SSLException tls) {
            throw new ApiException("TLS failed. The endpoint must present a valid HTTPS certificate.");
        } catch (IOException generic) {
            String detail = generic.getMessage();
            throw new ApiException(detail == null || detail.isEmpty()
                    ? "Could not complete the HTTPS request. Check the endpoint and model." : detail);
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    private static String read(InputStream stream) throws IOException {
        if (stream == null) return "";
        try (InputStream input = stream) {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            byte[] chunk = new byte[8192];
            for (int read; (read = input.read(chunk)) != -1;) {
                if (bytes.size() + read > MAX_RESPONSE) throw new ApiException("The response is too large.");
                bytes.write(chunk, 0, read);
            }
            return bytes.toString("UTF-8");
        }
    }

    private static final class ApiException extends IOException {
        private static final long serialVersionUID = 1L;

        ApiException(String message) {
            super(message);
        }
    }
}
