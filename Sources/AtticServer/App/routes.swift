import AtticAPI
import Vapor

func routes(_ app: Application) throws {
    let api = app.grouped("api", "v1")
    try api.register(collection: ServerInfoController())
    try api.register(collection: AuthController())
    try api.register(collection: IdentityController())
    try api.register(collection: ItemsController())
    try api.register(collection: SyncController())
    try api.register(collection: ShareController())
    try api.register(collection: CollabController())
    try api.register(collection: AdminController())

    try app.register(collection: WebController())
    try app.register(collection: StoragePageController())
    try app.register(collection: SignInWebController())
    try app.register(collection: PasskeyWebController())
    try app.register(collection: SharePageController())
    try app.register(collection: AdminWebController())
    try app.register(collection: AdminPeopleController())
    try app.register(collection: JoinWebController())
    try app.register(collection: OAuthController())
    try app.register(collection: MCPController())
    try app.register(collection: SetupController())
    try app.register(collection: DevController())
}
