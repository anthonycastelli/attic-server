import AtticAPI
import Vapor

// The shared models travel as JSON request and response bodies.
extension ServerInfo: @retroactive Content {}
extension IdentityDTO: @retroactive Content {}
extension AdminSetPasswordRequest: @retroactive Content {}
extension BrowserSignInStart: @retroactive Content {}
extension AppleSignInRequest: @retroactive Content {}
extension LinkAppleRequest: @retroactive Content {}
extension ExchangeCodeRequest: @retroactive Content {}
extension ItemDTO: @retroactive Content {}
extension LinkPreferencesDTO: @retroactive Content {}
extension UpdateLinkPreferencesRequest: @retroactive Content {}
extension ChildrenPage: @retroactive Content {}
extension CreateFolderRequest: @retroactive Content {}
extension UpdateItemRequest: @retroactive Content {}
extension VersionDTO: @retroactive Content {}
extension TrashEntryDTO: @retroactive Content {}
extension RewindPlan: @retroactive Content {}
extension RewindRequest: @retroactive Content {}
extension UserDTO: @retroactive Content {}
extension DeviceDTO: @retroactive Content {}
extension LoginRequest: @retroactive Content {}
extension RedeemInviteRequest: @retroactive Content {}
extension RefreshRequest: @retroactive Content {}
extension ChangePasswordRequest: @retroactive Content {}
extension TokenResponse: @retroactive Content {}
extension ChangesResponse: @retroactive Content {}
extension ChangesWaitResponse: @retroactive Content {}
extension CreateUploadRequest: @retroactive Content {}
extension UploadSessionDTO: @retroactive Content {}
extension CreateShareLinkRequest: @retroactive Content {}
extension ShareLinkDTO: @retroactive Content {}
extension SpaceMemberDTO: @retroactive Content {}
extension ShareFolderRequest: @retroactive Content {}
extension SharingInfoDTO: @retroactive Content {}
extension PersonDTO: @retroactive Content {}
extension AdminCreateUserRequest: @retroactive Content {}
extension AdminCreatedUser: @retroactive Content {}
extension AdminUpdateUserRequest: @retroactive Content {}
extension StorageReport: @retroactive Content {}
extension HealthReport: @retroactive Content {}
extension APIErrorBody: @retroactive Content {}
extension CommentDTO: @retroactive Content {}
extension CreateCommentRequest: @retroactive Content {}
extension NotificationsPage: @retroactive Content {}
extension ReadNotificationsRequest: @retroactive Content {}
