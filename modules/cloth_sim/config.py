def can_build(env, platform):
    return not env["disable_3d"]


def configure(env):
    pass


def get_doc_classes():
    return ["ClothBakeData", "ClothCollider3D", "ClothDynamicMesh", "ClothMesh3D", "ClothProfile", "ClothRigModifier3D", "ClothWindZone3D"]


def get_doc_path():
    return "doc_classes"
