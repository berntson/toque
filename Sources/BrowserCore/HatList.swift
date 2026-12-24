// The hats the app icon can wear (`look.hat`), in the order the settings show them. The drawing is
// in the Hats target (AppKit); this list is here so settings work without it.
public enum HatList {
    public static let all: [(id: String, label: String)] = [
        ("canada", "Canada"), ("maple-leafs", "Maple Leafs"), ("quebec", "Québec"), ("newfoundland", "Newfoundland"),
        ("alberta", "Alberta"), ("hudsons-bay", "Hudson's Bay"), ("uoft", "U of T"), ("ualberta", "U of A"),
        ("princeton", "Princeton"), ("usa", "USA"), ("sweden", "Sweden"), ("norway", "Norway"), ("finland", "Finland"),
    ]
}
