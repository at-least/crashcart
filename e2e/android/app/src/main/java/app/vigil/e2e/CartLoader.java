package app.vigil.e2e;

// R8 renames this class and method; the test expects vigil to name them
// again through the uploaded mapping
final class CartLoader {
    static String load(String cart) {
        if (cart == null) {
            throw new IllegalStateException("cart was null");
        }
        return cart.trim();
    }
}
