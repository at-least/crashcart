package app.vigil.e2e;

import vigil.sdk.Vigil;

// R8 renames this class and method, as it does CartLoader's: the test expects
// vigil to name the logged error's site again through the uploaded mapping
final class CartSaver {
    static void save(String cart) {
        if (cart == null) {
            Vigil.INSTANCE.log(Vigil.Severity.ERROR, "e2e cart.save_fail reason=offline");
        }
    }
}
