#if PAGE_BOLTS
import PageBolts
#endif

/// The compiled bolt-ons that both apps have, the iPhone's too (`BoltOns/pages/`); nothing in a copy without them.
@MainActor
public enum Extras {
    public static func install() {
        #if PAGE_BOLTS
        PageBolts.install()
        #endif
    }
}
