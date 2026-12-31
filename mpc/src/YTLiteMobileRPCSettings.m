#import <UIKit/UIKit.h>
#import "MPCDiscordClient.h"

NS_ASSUME_NONNULL_BEGIN

static NSString *const kYPMobileRPCEnabled = @"mpcLocalEnabled";

extern void YPMCMobileRPCSetEnabled(BOOL enabled);
extern void MPCLogMessage(NSString *message);
extern void MPCRepublishMobileRPCPresence(void);

static BOOL YPMCReadBool(NSString *key, BOOL defaultValue) {
    id v = [NSUserDefaults.standardUserDefaults objectForKey:key];
    return v ? [NSUserDefaults.standardUserDefaults boolForKey:key] : defaultValue;
}

static NSString *YPMCStatusText(MPCDiscordClient *client) {
    if (!client) return @"Discord Application ID が設定されていません";
    if (client.isReady) return @"接続済み — YouTube Plus の視聴状態を Discord に表示します";
    if ([client.status isEqualToString:@"connecting"]) return @"Discord に接続しています…";
    if ([client.status isEqualToString:@"refreshing"]) return @"Discord 認証を更新しています…";
    if ([client.status isEqualToString:@"reconnecting"]) return @"Discord に再接続しています…";
    if ([client.status hasPrefix:@"auth_"]) return @"認証の更新が必要です。Discord と再連携してください";
    if ([client.status isEqualToString:@"connected"]) return @"Discord に接続済み（準備中）";
    return @"未連携 — 「Discord と連携」をタップしてください";
}

static NSString *YPCMObtainOverlayScheme(void) {
    return @"discord-config_token";
}

static MPCDiscordClient *YPMobileDiscordClient(void) {
    return [MPCDiscordClient sharedClientForScheme:YPCMObtainOverlayScheme()];
}

static UIViewController *YPMCWindowRootController(void) {
    UIViewController *root = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        root = windowScene.windows.firstObject.rootViewController;
        if (root) break;
    }
    if (!root) root = UIApplication.sharedApplication.windows.firstObject.rootViewController;
    return root;
}

@interface YTLiteMobileRPCSettingsController : UITableViewController
@property (nonatomic, strong) UISwitch *displaySwitch;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, weak) UITableViewCell *statusCell;
@property (nonatomic, strong) UISwitch *seekBarSwitch;
@property (nonatomic, strong) UISwitch *btn1Switch;
@property (nonatomic, strong) UISwitch *btn2Switch;
@end

@implementation YTLiteMobileRPCSettingsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Mobile Discord RPC";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closeTapped)];
    self.displaySwitch = [UISwitch new];
    self.displaySwitch.on = [NSUserDefaults.standardUserDefaults boolForKey:kYPMobileRPCEnabled];
    [self.displaySwitch addTarget:self action:@selector(displayChanged:) forControlEvents:UIControlEventValueChanged];

    self.seekBarSwitch = [UISwitch new];
    self.seekBarSwitch.on = YPMCReadBool(@"mpcSeekBarEnabled", YES);
    [self.seekBarSwitch addTarget:self action:@selector(seekBarChanged:) forControlEvents:UIControlEventValueChanged];

    self.btn1Switch = [UISwitch new];
    self.btn1Switch.on = YPMCReadBool(@"mpcButton1Enabled", YES);
    self.btn1Switch.tag = 1;
    [self.btn1Switch addTarget:self action:@selector(buttonSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    self.btn2Switch = [UISwitch new];
    self.btn2Switch.on = YPMCReadBool(@"mpcButton2Enabled", NO);
    self.btn2Switch.tag = 2;
    [self.btn2Switch addTarget:self action:@selector(buttonSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    self.statusLabel = [UILabel new];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    self.statusLabel.textColor = UIColor.secondaryLabelColor;
    __weak typeof(self) weakSelf = self;
    YPMobileDiscordClient().statusChanged = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refreshStatus]; });
    };
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshStatus];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)displayChanged:(UISwitch *)sender {
    BOOL on = sender.isOn;
    dispatch_async(dispatch_get_main_queue(), ^{
        YPMCMobileRPCSetEnabled(on);
        [self refreshStatus];
    });
}

- (void)seekBarChanged:(UISwitch *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.isOn forKey:@"mpcSeekBarEnabled"];
    MPCRepublishMobileRPCPresence();
}

- (void)buttonSwitchChanged:(UISwitch *)sender {
    NSString *key = sender.tag == 2 ? @"mpcButton2Enabled" : @"mpcButton1Enabled";
    [NSUserDefaults.standardUserDefaults setBool:sender.isOn forKey:key];
    MPCRepublishMobileRPCPresence();
}

- (void)refreshStatus {
    self.displaySwitch.on = [NSUserDefaults.standardUserDefaults boolForKey:kYPMobileRPCEnabled];
    NSString *text = YPMCStatusText(YPMobileDiscordClient());
    self.statusLabel.text = text;
    self.statusCell.detailTextLabel.text = text;
}

- (void)showTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    alert.popoverPresentationController.sourceView = self.view;
    alert.popoverPresentationController.sourceRect = self.view.bounds;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)editTextWithTitle:(NSString *)title initial:(NSString *)initial placeholder:(NSString *)placeholder key:(NSString *)key {
    [self editTextWithTitle:title initial:initial placeholder:placeholder key:key allowEmpty:NO];
}

- (void)editTextWithTitle:(NSString *)title initial:(NSString *)initial placeholder:(NSString *)placeholder key:(NSString *)key allowEmpty:(BOOL)allowEmpty {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = initial;
        tf.placeholder = placeholder;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        if (text.length || allowEmpty) [NSUserDefaults.standardUserDefaults setObject:text forKey:key];
        else [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
        MPCRepublishMobileRPCPresence();
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }]];
    alert.popoverPresentationController.sourceView = self.view;
    alert.popoverPresentationController.sourceRect = self.view.bounds;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)editURLWithTitle:(NSString *)title key:(NSString *)key {
    NSString *fallback = [key hasPrefix:@"mpcButton1"] ? @"{video_url}" : @"{channel_url}";
    NSString *current = [NSUserDefaults.standardUserDefaults stringForKey:key] ?: fallback;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:@"動画URL / チャンネルURL を選ぶか、カスタムURL（{video_url} 等のプレースホルダー可）を指定してください" preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"今再生中の動画の URL" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [NSUserDefaults.standardUserDefaults setObject:@"{video_url}" forKey:key];
        MPCRepublishMobileRPCPresence();
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"チャンネルの URL" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [NSUserDefaults.standardUserDefaults setObject:@"{channel_url}" forKey:key];
        MPCRepublishMobileRPCPresence();
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"カスタム URL を入力…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self editTextWithTitle:@"カスタム URL" initial:[current isEqualToString:@"{video_url}"] || [current isEqualToString:@"{channel_url}"] ? @"" : current placeholder:@"https://example.com/..." key:key];
        });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = self.view.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)connectTapped {
    MPCDiscordClient *client = YPMobileDiscordClient();
    if (!client) {
        [self showTitle:@"Discord 未設定" message:@"このビルドには Discord Application ID が含まれていません。"];
        return;
    }
    if (client.isAuthorizing) return;
    [client beginExternalAuthorizationWithCompletion:^(NSString *error) {
        [self refreshStatus];
        if (error) [self showTitle:@"Discord と連携できません" message:error];
    }];
    self.statusLabel.text = @"Safari で認可してください（URL をコピーしました）";
}

- (void)signOutTapped {
    MPCDiscordClient *client = YPMobileDiscordClient();
    if (!client) return;
    [client signOut];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kYPMobileRPCEnabled];
    [self refreshStatus];
    [self showTitle:@"連携を解除しました" message:@"Discord の認証情報と表示を取り消しました。"];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 2;
        case 1: return 2;
        case 2: return 8;
        default: return 3;
    }
}

- (nullable NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"表示";
        case 1: return @"Discord アカウント";
        case 2: return @"名前・Details / State / シークバー";
        case 3: return @"ボタン 1";
        default: return @"ボタン 2";
    }
}

- (nullable NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case 0: {
            NSString *base = @"有効にすると YTLite の視聴情報をこの iPhone から直接 Discord に送ります。";
            NSString *log = [NSUserDefaults.standardUserDefaults stringForKey:@"mpcDebugLog"] ?: @"";
            return [base stringByAppendingFormat:@"\n\n--- Debug Log ---\n%@", log];
        }
        case 1:
            return @"初回のみ Safari で Discord の認可を行います。トークンはこのアプリの Keychain にのみ保存されます。";
        case 2:
            return @"カードの上から「アプリ名・Details(1行目)・State(2行目)・Large Image Text(3行目)」の順に並びます。3行目は空欄保存で非表示にできます。アプリ名を変えても Discord 側のアプリ名に戻る場合は Developer Portal の Name を変更してください。";
        case 3:
        case 4:
            return @"Discord のボタンは最大2個まで表示されます。URL は {video_url}（動画）・{channel_url}（チャンネル）・任意の https:// URL（プレースホルダー併用可）を指定できます。";
    }
    return nil;
}

- (UITableViewCell *)cellWithStyle:(UITableViewCellStyle)style {
    NSString *identifier = [NSString stringWithFormat:@"mpc-%ld", (long)style];
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:identifier];
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.textColor = UIColor.labelColor;
    cell.textLabel.text = nil;
    cell.detailTextLabel.text = nil;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
            cell.textLabel.text = @"YouTube Plus の視聴状態を Discord に表示";
            cell.accessoryView = self.displaySwitch;
            return cell;
        }
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
        cell.textLabel.text = @"Discord 接続状態";
        cell.detailTextLabel.text = YPMCStatusText(YPMobileDiscordClient());
        self.statusCell = cell;
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Discord と連携";
            cell.detailTextLabel.text = @"Safari で Discord の認可画面を開きます";
            MPCDiscordClient *client = YPMobileDiscordClient();
            BOOL busy = client.isAuthorizing;
            cell.selectionStyle = busy ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            cell.accessoryType = busy ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = @"連携を解除する";
            cell.textLabel.textColor = UIColor.systemRedColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
        return cell;
    }
    if (indexPath.section == 2) {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        if (indexPath.row == 0) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"アプリ名（上部の名前）";
            cell.detailTextLabel.text = [d stringForKey:@"mpcActivityName"] ?: @"YouTube Plus";
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"Details のテンプレート（1行目）";
            cell.detailTextLabel.text = [d stringForKey:@"mpcDetailsTemplate"] ?: @"{title}";
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 2) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"State のテンプレート（2行目）";
            cell.detailTextLabel.text = [d stringForKey:@"mpcStateTemplate"] ?: @"{channel}";
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 3) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"3行目（Large Image Text）";
            id lt = [d objectForKey:@"mpcLargeTextTemplate"];
            if (!lt) cell.detailTextLabel.text = @"{title}（初期値：タイトルと同じ）";
            else if ([(NSString *)lt length] == 0) cell.detailTextLabel.text = @"（空欄のため3行目は非表示）";
            else cell.detailTextLabel.text = lt;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 4) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"ステータスの種類";
            NSString *t = [d stringForKey:@"mpcActivityType"];
            if (!t) t = YPMCReadBool(@"mpcSeekBarEnabled", YES) ? @"listening" : @"watching";
            if ([t isEqualToString:@"playing"]) cell.detailTextLabel.text = @"プレイ中（Playing）";
            else if ([t isEqualToString:@"listening"]) cell.detailTextLabel.text = @"再生中（Listening）";
            else cell.detailTextLabel.text = @"視聴中（Watching）";
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 5) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
            cell.textLabel.text = @"シークバーを表示";
            self.seekBarSwitch.on = YPMCReadBool(@"mpcSeekBarEnabled", YES);
            cell.accessoryView = self.seekBarSwitch;
            return cell;
        }
        if (indexPath.row == 6) {
            UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"ステータス欄の表示テキスト";
            NSString *sm = [d stringForKey:@"mpcStatusDisplay"] ?: @"name";
            if ([sm isEqualToString:@"details"]) cell.detailTextLabel.text = @"Details（1行目のテンプレート）";
            else if ([sm isEqualToString:@"state"]) cell.detailTextLabel.text = @"State（2行目のテンプレート）";
            else cell.detailTextLabel.text = @"アプリ名（上部の名前と同じ）";
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
        cell.textLabel.text = @"名前・テンプレートをデフォルトに戻す";
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.textLabel.textColor = UIColor.systemBlueColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    BOOL isSecond = (indexPath.section == 4);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (indexPath.row == 0) {
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
        cell.textLabel.text = isSecond ? @"ボタン2を表示" : @"ボタン1を表示";
        UISwitch *sw = isSecond ? self.btn2Switch : self.btn1Switch;
        sw.on = isSecond ? YPMCReadBool(@"mpcButton2Enabled", NO) : YPMCReadBool(@"mpcButton1Enabled", YES);
        cell.accessoryView = sw;
        return cell;
    }
    if (indexPath.row == 1) {
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
        cell.textLabel.text = @"ラベル";
        NSString *label = [d stringForKey:isSecond ? @"mpcButton2Label" : @"mpcButton1Label"];
        cell.detailTextLabel.text = label ?: (isSecond ? @"チャンネル" : @"Watch on YouTube");
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
    cell.textLabel.text = @"URL";
    NSString *url = [d stringForKey:isSecond ? @"mpcButton2URL" : @"mpcButton1URL"];
    cell.detailTextLabel.text = url ?: (isSecond ? @"{channel_url}" : @"{video_url}");
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        if (indexPath.row == 0) [self connectTapped];
        else [self signOutTapped];
        return;
    }
    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:@"mpcActivityName"] ?: @"YouTube Plus";
            [self editTextWithTitle:@"アプリ名（カード上部の名前）" initial:cur placeholder:@"YouTube Plus" key:@"mpcActivityName"];
        } else if (indexPath.row == 1) {
            NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:@"mpcDetailsTemplate"] ?: @"{title}";
            [self editTextWithTitle:@"Details のテンプレート" initial:cur placeholder:@"{title}" key:@"mpcDetailsTemplate"];
        } else if (indexPath.row == 2) {
            NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:@"mpcStateTemplate"] ?: @"{channel}";
            [self editTextWithTitle:@"State のテンプレート" initial:cur placeholder:@"{channel}" key:@"mpcStateTemplate"];
        } else if (indexPath.row == 3) {
            id cur = [NSUserDefaults.standardUserDefaults objectForKey:@"mpcLargeTextTemplate"];
            NSString *initial = cur ? (NSString *)cur : @"{title}";
            [self editTextWithTitle:@"3行目（Large Image Text）" initial:initial placeholder:@"空欄にすると3行目を非表示" key:@"mpcLargeTextTemplate" allowEmpty:YES];
        } else if (indexPath.row == 4) {
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"ステータスの種類" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            __weak typeof(self) weakSelf = self;
            NSArray *types = @[@"playing", @"watching", @"listening"];
            NSArray *labels = @[@"プレイ中（Playing）", @"視聴中（Watching）", @"再生中（Listening）"];
            for (NSUInteger i = 0; i < types.count; i++) {
                NSString *tv = types[i];
                [sheet addAction:[UIAlertAction actionWithTitle:labels[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    [NSUserDefaults.standardUserDefaults setObject:tv forKey:@"mpcActivityType"];
                    MPCRepublishMobileRPCPresence();
                    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
            sheet.popoverPresentationController.sourceView = self.view;
            sheet.popoverPresentationController.sourceRect = self.view.bounds;
            [self presentViewController:sheet animated:YES completion:nil];
        } else if (indexPath.row == 6) {
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"ステータス欄の表示テキスト" message:@"メンバー一覧のステータスに表示される1行目を選びます" preferredStyle:UIAlertControllerStyleActionSheet];
            __weak typeof(self) weakSelf = self;
            NSArray *modes = @[@"name", @"details", @"state"];
            NSArray *labels = @[@"アプリ名（上部の名前）", @"Details（1行目のテンプレート）", @"State（2行目のテンプレート）"];
            for (NSUInteger i = 0; i < modes.count; i++) {
                NSString *mv = modes[i];
                [sheet addAction:[UIAlertAction actionWithTitle:labels[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    [NSUserDefaults.standardUserDefaults setObject:mv forKey:@"mpcStatusDisplay"];
                    MPCRepublishMobileRPCPresence();
                    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
            sheet.popoverPresentationController.sourceView = self.view;
            sheet.popoverPresentationController.sourceRect = self.view.bounds;
            [self presentViewController:sheet animated:YES completion:nil];
        } else if (indexPath.row == 7) {
            NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
            [d removeObjectForKey:@"mpcActivityName"];
            [d removeObjectForKey:@"mpcDetailsTemplate"];
            [d removeObjectForKey:@"mpcStateTemplate"];
            [d removeObjectForKey:@"mpcLargeTextTemplate"];
            MPCRepublishMobileRPCPresence();
            dispatch_async(dispatch_get_main_queue(), ^{ [self.tableView reloadData]; });
        }
        return;
    }
    if (indexPath.section == 3 || indexPath.section == 4) {
        BOOL second = (indexPath.section == 4);
        if (indexPath.row == 1) {
            NSString *key = second ? @"mpcButton2Label" : @"mpcButton1Label";
            NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:key] ?: (second ? @"チャンネル" : @"Watch on YouTube");
            [self editTextWithTitle:@"ボタンのラベル" initial:cur placeholder:@"Watch on YouTube" key:key];
        } else if (indexPath.row == 2) {
            [self editURLWithTitle:@"ボタンの URL" key:(second ? @"mpcButton2URL" : @"mpcButton1URL")];
        }
    }
}

@end

void YPMCPresentMobileRPCSettings(void) {
    static NSInteger attempts = 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = YPMCWindowRootController();
        if (!presenter) {
            if (++attempts < 8) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    YPMCPresentMobileRPCSettings();
                });
            }
            return;
        }
        attempts = 0;
        while (presenter.presentedViewController) {
            if ([presenter.presentedViewController isKindOfClass:YTLiteMobileRPCSettingsController.class]) return;
            presenter = presenter.presentedViewController;
        }
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[YTLiteMobileRPCSettingsController new]];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [presenter presentViewController:nav animated:YES completion:nil];
    });
}

NS_ASSUME_NONNULL_END
