package org.fidebookos.ai;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.Configuration;
import android.os.Bundle;
import android.text.InputType;
import android.view.ViewGroup;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Spinner;
import android.widget.TextView;
import android.widget.Toast;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.io.IOException;
import java.net.URI;
import java.util.ArrayList;
import java.util.List;

public final class MainActivity extends Activity {
    private static final int MAX_TEXT = 24_000;
    private static final String[] TOOLS = {"Chat", "Summarize", "Help me write", "Translate", "Explain", "Action items"};
    private static final String[] INSTRUCTIONS = {
        "Answer the user's question and continue the conversation.",
        "Summarize the provided text. Retain key details and avoid adding claims.",
        "Rewrite the provided text for clarity and preserve its meaning. Honor any requested tone.",
        "Translate the supplied text into the requested language. If omitted, ask which language.",
        "Explain the supplied material in plain language with an example when helpful.",
        "Extract action items from the supplied text. Include owners and deadlines only when stated."
    };

    private final List<JSONObject> chat = new ArrayList<>();
    private SharedPreferences preferences;
    private Credentials credentials;
    private String sessionKey = "";
    private String sessionEndpoint = "";
    private EditText prompt;
    private TextView status;
    private TextView result;
    private Spinner tools;
    private Button run;
    private Button provider;
    private Button reset;

    @Override public void onCreate(Bundle saved) {
        if ((getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                != Configuration.UI_MODE_NIGHT_YES) {
            setTheme(android.R.style.Theme_Material_Light_NoActionBar);
        }
        super.onCreate(saved);
        getWindow().setFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE,
                android.view.WindowManager.LayoutParams.FLAG_SECURE);
        preferences = getSharedPreferences("connection", MODE_PRIVATE);
        credentials = new Credentials(preferences);
        buildWorkspace();
        importText(getIntent());
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        importText(intent);
    }

    private void importText(Intent intent) {
        if (Intent.ACTION_SEND.equals(intent.getAction()) && "text/plain".equals(intent.getType())) {
            CharSequence text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
            if (text != null) prompt.setText(text.subSequence(0, Math.min(MAX_TEXT, text.length())));
        }
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private TextView label(String text, int size) {
        TextView view = new TextView(this);
        view.setText(text);
        view.setTextSize(size);
        return view;
    }

    private Button button(String title, Runnable click) {
        Button view = new Button(this);
        view.setText(title);
        view.setOnClickListener(v -> click.run());
        return view;
    }

    private void buildWorkspace() {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setFitsSystemWindows(true);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(dp(24), dp(30), dp(24), dp(24));
        scroll.addView(page);
        page.addView(label("FideBook AI", 32));
        status = label("", 15);
        status.setAccessibilityLiveRegion(TextView.ACCESSIBILITY_LIVE_REGION_POLITE);
        page.addView(status);
        provider = button("API connection", this::connectionDialog);
        page.addView(provider, new ViewGroup.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(52)));

        tools = new Spinner(this);
        tools.setContentDescription("AI tool");
        ArrayAdapter<String> adapter = new ArrayAdapter<>(this, android.R.layout.simple_spinner_item, TOOLS);
        adapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        tools.setAdapter(adapter);
        page.addView(tools, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(48)));

        prompt = new EditText(this);
        prompt.setHint("Enter a prompt or paste text");
        prompt.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE
                | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        prompt.setFilters(new android.text.InputFilter[] {new android.text.InputFilter.LengthFilter(MAX_TEXT)});
        prompt.setMinLines(4);
        prompt.setMaxLines(10);
        page.addView(prompt);
        LinearLayout controls = new LinearLayout(this);
        run = button("Send", this::send);
        reset = button("New session", () -> { chat.clear(); prompt.setText(""); result.setText(""); });
        controls.addView(run);
        controls.addView(reset);
        controls.addView(button("Copy result", this::copy));
        page.addView(controls);
        page.addView(label("Result", 19));
        result = label("", 16);
        result.setTextIsSelectable(true);
        result.setPadding(0, dp(12), 0, dp(20));
        page.addView(result, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT));
        setContentView(scroll);
        showProvider();
    }

    private void showProvider() {
        String endpoint = preferences.getString("endpoint", "");
        status.setText(endpoint.isEmpty() ? "Add an API connection to get started."
                : "Requests go to " + URI.create(endpoint).getHost() + " · "
                    + preferences.getString("model", ""));
    }

    private EditText field(LinearLayout form, String title, String value, int type) {
        TextView titleView = label(title, 14);
        form.addView(titleView);
        EditText edit = new EditText(this);
        edit.setId(android.view.View.generateViewId());
        titleView.setLabelFor(edit.getId());
        edit.setInputType(type);
        edit.setSingleLine(true);
        edit.setSaveEnabled(false);
        edit.setText(value);
        form.addView(edit);
        return edit;
    }

    private void connectionDialog() {
        LinearLayout form = new LinearLayout(this);
        form.setOrientation(LinearLayout.VERTICAL);
        form.setPadding(dp(22), dp(8), dp(22), 0);
        EditText endpoint = field(form, "API base URL", preferences.getString("endpoint", ""),
                InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        endpoint.setHint("https://provider.example/v1");
        EditText model = field(form, "Model ID", preferences.getString("model", ""), InputType.TYPE_CLASS_TEXT);
        EditText key = field(form, "API key", "", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        key.setHint(preferences.contains("token") || hasSessionKey(preferences.getString("endpoint", "")) ? "A key is already set" : "Required");
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle("OpenAI-compatible API")
                .setView(form).setPositiveButton("Save", null)
                .setNeutralButton("Forget key", (d, w) -> { credentials.clear(); sessionKey = ""; chat.clear(); showProvider(); })
                .setNegativeButton("Cancel", null).create();
        if (dialog.getWindow() != null) dialog.getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        dialog.show();
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            String address;
            try {
                address = AiClient.completionUri(endpoint.getText().toString()).toString();
            } catch (IllegalArgumentException invalid) {
                endpoint.setError("Enter a valid HTTPS API base URL.");
                return;
            }
            String modelId = model.getText().toString().trim();
            if (modelId.isEmpty()) {
                model.setError("Enter the provider's model ID.");
                return;
            }
            String token = key.getText().toString().trim();
            boolean sameAddress = address.equals(preferences.getString("endpoint", ""));
            if (token.isEmpty() && (!sameAddress || (!preferences.contains("token") && !hasSessionKey(address)))) {
                key.setError("Enter an API key for this endpoint.");
                return;
            }
            if (token.indexOf('\n') >= 0 || token.indexOf('\r') >= 0) {
                key.setError("The API key must be a single line.");
                return;
            }
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(false);
            dialog.setCancelable(false);
            new Thread(() -> {
                boolean sessionOnly = false;
                try {
                    credentials.update(address, modelId, token);
                } catch (Exception noKeystore) {
                    try {
                        if (token.isEmpty()) throw noKeystore;
                        credentials.clear();
                        credentials.update(address, modelId, "");
                        sessionOnly = true;
                    } catch (Exception writeFailure) {
                        runOnUiThread(() -> {
                            if (isDestroyed()) return;
                            key.setError("Could not save connection settings.");
                            dialog.setCancelable(true);
                            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(true);
                        });
                        return;
                    }
                }
                final boolean temporary = sessionOnly;
                runOnUiThread(() -> {
                    if (isDestroyed()) return;
                    if (!token.isEmpty()) {
                        sessionKey = temporary ? token : "";
                        sessionEndpoint = temporary ? address : "";
                    }
                    if (temporary) Toast.makeText(this, "Secure key storage is unavailable. The key will stay in this session only.",
                            Toast.LENGTH_LONG).show();
                    chat.clear();
                    dialog.dismiss();
                    showProvider();
                });
            }, "FideBook AI settings").start();
        });
    }

    private static JSONObject message(String role, String content) throws JSONException {
        return new JSONObject().put("role", role).put("content", content);
    }

    private boolean hasSessionKey(String endpoint) {
        return endpoint.equals(sessionEndpoint) && !sessionKey.isEmpty();
    }

    private void send() {
        String endpoint = preferences.getString("endpoint", "");
        if (endpoint.isEmpty()) { connectionDialog(); return; }
        String text = prompt.getText().toString().trim();
        if (text.isEmpty()) { prompt.setError("Enter text to send."); return; }

        int tool = tools.getSelectedItemPosition();
        String model = preferences.getString("model", "");
        String temporaryKey = hasSessionKey(endpoint) ? sessionKey : "";
        JSONObject turn;
        JSONArray messages = new JSONArray();
        try {
            turn = message("user", text);
            messages.put(message("system", INSTRUCTIONS[tool]));
            if (tool == 0) {
                for (int i = Math.max(0, chat.size() - 12); i < chat.size(); i++) messages.put(chat.get(i));
            }
            messages.put(turn);
        } catch (Exception unavailable) {
            status.setText("The saved key could not be opened. Re-enter it under API connection.");
            return;
        }

        run.setEnabled(false);
        provider.setEnabled(false);
        reset.setEnabled(false);
        status.setText("Waiting for " + URI.create(endpoint).getHost() + "…");
        new Thread(() -> {
            try {
                String key;
                try {
                    key = temporaryKey.isEmpty() ? credentials.read(endpoint) : temporaryKey;
                } catch (Exception invalidKey) {
                    runOnUiThread(() -> {
                        if (isDestroyed()) return;
                        finishRequest();
                        status.setText("The saved key could not be opened. Re-enter it under API connection.");
                    });
                    return;
                }
                if (key.isEmpty()) {
                    runOnUiThread(() -> {
                        if (isDestroyed()) return;
                        finishRequest();
                        showProvider();
                        connectionDialog();
                    });
                    return;
                }
                String answer = AiClient.complete(URI.create(endpoint), key, model, messages);
                runOnUiThread(() -> {
                    if (isDestroyed()) return;
                    if (tool == 0) {
                        chat.add(turn);
                        try { chat.add(message("assistant", answer)); }
                        catch (JSONException impossible) { chat.clear(); }
                        if (chat.size() > 12) chat.subList(0, chat.size() - 12).clear();
                        if (prompt.getText().toString().trim().equals(text)) prompt.setText("");
                    }
                    result.setText(answer);
                    finishRequest();
                    showProvider();
                });
            } catch (Exception error) {
                runOnUiThread(() -> {
                    if (isDestroyed()) return;
                    finishRequest();
                    String detail = error instanceof IOException ? error.getMessage() : null;
                    status.setText(detail != null && (detail.startsWith("The provider") || detail.startsWith("The response")
                            || detail.startsWith("The model")) ? detail : "Could not complete the HTTPS request. Check the endpoint and model.");
                });
            }
        }, "FideBook AI request").start();
    }

    private void finishRequest() {
        run.setEnabled(true);
        provider.setEnabled(true);
        reset.setEnabled(true);
    }

    private void copy() {
        if (result.length() == 0) return;
        getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("FideBook AI", result.getText()));
    }
}
