package app.crashcart.e2e;

import crashcart.sdk.Crashcart;

// R8 renames this class and method, as it does CartLoader's: the test expects
// crashcart to name the logged error's site again through the uploaded mapping
final class CartSaver {
    static void save(String cart) {
        if (cart == null) {
            Crashcart.INSTANCE.log(Crashcart.Severity.ERROR, "e2e cart.save_fail reason=offline");
        }
    }
}
