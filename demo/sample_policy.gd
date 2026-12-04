extends RefCounted
## Only the two authored garments belong to this example's wardrobe.

static func item_hidden(_model: String, item: String) -> bool:
	return item not in ["shoe", "sock"]


static func item_locked(_model: String, item: String, _worn: Dictionary) -> bool:
	return item_hidden(_model, item)
