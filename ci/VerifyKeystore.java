import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.util.Arrays;
import java.util.List;
import java.util.Properties;

class VerifyKeystore {
    public static void main(String[] args) {
        File keystore = new File(args[0]);
        File properties = new File(args[1]);
        List<String> passwordKeys = Arrays.asList(args).subList(2, args.length);

        String password = findPassword(load(properties), passwordKeys);
        if (password == null) {
            fail("no store password in " + properties + " (looked for: " + String.join(", ", passwordKeys) + ")");
        }
        open(keystore, password);
    }

    static Properties load(File file) {
        Properties properties = new Properties();
        try (FileInputStream in = new FileInputStream(file)) {
            properties.load(in);
        } catch (IOException | IllegalArgumentException e) {
            fail("cannot read " + file + ": " + e.getMessage());
        }
        return properties;
    }

    static String findPassword(Properties properties, List<String> keys) {
        for (String key : keys) {
            String value = properties.getProperty(key, "");
            if (!value.isEmpty()) return value;
        }
        return null;
    }

    static void open(File keystore, String password) {
        try {
            KeyStore.getInstance(keystore, password.toCharArray());
        } catch (IOException | GeneralSecurityException | IllegalArgumentException e) {
            fail("keystore did not open: " + e);
        }
    }

    static void fail(String reason) {
        System.err.println("ERROR: " + reason);
        System.exit(1);
    }
}
