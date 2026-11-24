package org.fidebookos.ai;

import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.Map;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

final class Credentials {
    private static final String ALIAS = "FideBookAiApiKey";
    private final SharedPreferences preferences;

    Credentials(SharedPreferences preferences) {
        this.preferences = preferences;
    }

    private SecretKey key(boolean create) throws Exception {
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        if (store.containsAlias(ALIAS)) return (SecretKey) store.getKey(ALIAS, null);
        if (!create) throw new IllegalStateException("API key storage was reset.");
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
        return generator.generateKey();
    }

    String read(String endpoint) throws Exception {
        Map<String, ?> saved = preferences.getAll();
        if (!endpoint.equals(saved.get("endpoint"))) return "";
        String ciphertext = (String) saved.get("token");
        if (ciphertext == null) return "";
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key(false), new GCMParameterSpec(128,
                Base64.decode((String) saved.get("iv"), Base64.NO_WRAP)));
        return new String(cipher.doFinal(Base64.decode(ciphertext, Base64.NO_WRAP)), StandardCharsets.UTF_8);
    }

    void update(String endpoint, String model, String token) throws Exception {
        SharedPreferences.Editor changes = preferences.edit().putString("endpoint", endpoint).putString("model", model);
        if (!token.isEmpty()) {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, key(true));
            changes.putString("iv", Base64.encodeToString(cipher.getIV(), Base64.NO_WRAP));
            changes.putString("token", Base64.encodeToString(cipher.doFinal(
                    token.getBytes(StandardCharsets.UTF_8)), Base64.NO_WRAP));
        } else if (!endpoint.equals(preferences.getString("endpoint", ""))) {
            changes.remove("token").remove("iv");
        }
        if (!changes.commit()) throw new IllegalStateException("Could not save connection settings.");
    }

    void clear() {
        preferences.edit().remove("token").remove("iv").apply();
    }
}
