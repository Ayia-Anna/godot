extends SceneTree


func _initialize() -> void:
	var registered := ClassDB.class_exists("ClothBakeData") or ClassDB.class_exists("ClothMesh3D") or ClassDB.class_exists("ClothWindZone3D") or ClassDB.class_exists("ClothProfile") or ClassDB.class_exists("ClothRigModifier3D") or ClassDB.class_exists("ClothDynamicMesh") or ClassDB.class_exists("ClothCollider3D")
	print("Cloth classes registered: ", registered)
	quit(int(registered))
