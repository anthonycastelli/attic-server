import AtticAPI
import Vapor

func routes(_ app: Application) throws {
    let api = app.grouped("api", "v1")
    try api.register(collection: ServerInfoController())
    try api.register(collection: AuthController())
    try api.register(collection: ItemsController())
    try api.register(collection: SyncController())
    try api.register(collection: ShareController())
    try api.register(collection: AdminController())
}
