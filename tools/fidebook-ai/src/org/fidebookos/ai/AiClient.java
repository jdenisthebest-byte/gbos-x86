package org.fidebookos.ai;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import javax.net.ssl.HttpsURLConnection;

final class AiClient {
    static URI completionUri(String endpoint) {
        URI uri = URI.create(endpoint.trim());
        if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null
                || uri.getRawQuery() != null || uri.getRawUserInfo() != null
                || uri.getRawFragment() != null) {
            throw new IllegalArgumentException("Enter an HTTPS API base URL without a query or credentials.");
        }
        String base = uri.toASCIIString().replaceAll("/+$", "");
        return URI.create(base.endsWith("/chat/completions") ? base : base + "/chat/completions");
    }

    static String complete(URI endpoint, String token, String model, JSONArray messages) throws Exception {
        byte[] body = new JSONObject().put("model", model).put("messages", messages)
                .put("stream", false).toString().getBytes(StandardCharsets.UTF_8);
        HttpsURLConnection connection = (HttpsURLConnection) endpoint.toURL().openConnection();
        try {
            connection.setRequestMethod("POST");
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout(15_000);
            connection.setReadTimeout(60_000);
            connection.setRequestProperty("Authorization", "Bearer " + token);
            connection.setRequestProperty("Content-Type", "application/json");
            connection.setRequestProperty("Accept", "application/json");
            connection.setDoOutput(true);
            connection.setFixedLengthStreamingMode(body.length);
            try (OutputStream output = connection.getOutputStream()) {
                output.write(body);
            }
            int status = connection.getResponseCode();
            if (status == 401 || status == 403) {
                throw new IOException("The provider rejected the API key or model access (HTTP " + status + ").");
            }
            if (status == 429) throw new IOException("The provider rate limit or quota was reached (HTTP 429).");
            if (status < 200 || status >= 300) throw new IOException("The provider returned HTTP " + status + ".");
            try (InputStream input = connection.getInputStream()) {
                ByteArrayOutputStream bytes = new ByteArrayOutputStream();
                byte[] chunk = new byte[8192];
                for (int read; (read = input.read(chunk)) != -1;) {
                    if (bytes.size() + read > 2_000_000) throw new IOException("The response is too large.");
                    bytes.write(chunk, 0, read);
                }
                String answer = new JSONObject(bytes.toString("UTF-8"))
                        .getJSONArray("choices").getJSONObject(0).getJSONObject("message").getString("content");
                if (answer.trim().isEmpty() || answer.equals("null")) throw new IOException("The model returned no text.");
                return answer;
            }
        } finally {
            connection.disconnect();
        }
    }
}
