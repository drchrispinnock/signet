{id: ID110-starting_1_Getting, sample: true}
# Getting Started

{id: ID110-starting_2_Installati}
## Installation

[Signet](https://signetwallet.org) is an open-source project and the source code is available from GitHub. The original version was written for the Mac, but it's recently been ported to Windows and Linux. Each version has its own GitHub repository and release page. The main website for Signet is at [signetwallet.org](https://signetwallet.org) and there are direct download links for Mac and Windows there. For Linux, you can download the packages or for Debian Linux, you can use APT. 

![](110/downloadlinks.png)

You can also build Signet from the source code, but we will leave that for the adventurous. The Linux version also builds on FreeBSD. The source code repositories for each project are here:

{width: "100%", column-widths: "20% 80%"}
| Platform                                                    | Repository                                       |
| ----------------------------------------------------------- | ------------------------------------------------ |
| [Mac](https://github.com/drchrispinnock/signet)             | https://github.com/drchrispinnock/signet         |
| [Windows](https://github.com/drchrispinnock/signet-windows) | https://github.com/drchrispinnock/signet-windows |
| [Linux](https://github.com/drchrispinnock/signet-gtk)       | https://github.com/drchrispinnock/signet-gtk     |

The first thing we need to do is install Signet. Let's look at each platform in turn, starting with the Mac.

{id: ID110-starting_3_Mac}
### Mac

The Mac version is written in [Swift](https://www.swift.org) and is built with the standard Xcode tools from Apple. Pre-built binaries are available from the [release page](https://github.com/drchrispinnock/signet/releases). At the moment, it is not in the Mac App Store. Also, we only support Macs with Apple Silicon.

Installing Signet is the same as most stand-alone Apple Mac applications: download the latest version and move it to the Applications folder. Go to [signetwallet.org](https://signetwallet.org) and under the Mac section in the table, click the download link. Double-click the file in your Downloads directory and your Mac will open it. Drag the Signet application into your Applications folder.

![](110/finder.png)

On the first run, you will get this message because it is a stand-alone application from outside the App Store:

![](110/warning.png)

Click `Open` and continue.

{id: ID110-starting_3_Windows}
### Windows

The Windows version is written in C# and was ported from the Mac version by Claude. Claude and I chose C# over Swift. At the moment, Swift can build Windows applications, including GUI apps, but the tooling, especially for user interfaces, is still immature. Maybe in the future, we will rewrite the Windows version in Swift to help unify the three platforms.

To install Signet on Windows, go to [signetwallet.org](https://signetwallet.org) and choose the right link from the table under the Windows section. If you have an Intel/AMD-based machine, choose `x64`. If you have an ARM-based machine, use `arm64`. Download the file. Windows may warn you that the `exe` file isn't commonly downloaded. If it does, click the three dots and choose `Keep`. The next window will show you that the file is signed by me. Choose `Keep anyway` instead of `Delete`. Then click `Open file` and the installer will run.

Signet will install and Windows will put an icon on your Desktop so that you can find and run it easily. You can also pin it to your taskbar when you run it.

{id: ID110-starting_3_Linux}
### Linux

The Linux version is written in [Swift](https://www.swift.org) using the code from the Mac version. The graphical library is GTK.

The easiest Linux platform to install Signet on is Debian Linux 13 on an Intel/AMD processor because there are pre-built packages in an APT repository. However, on the [release page](https://github.com/drchrispinnock/signet-gtk) there are other packages and more formats will be supported in the future. To use Signet on Debian Linux 13, you'll need to be running a graphical desktop environment. You can, of course, run the application and display it on another machine using X11 forwarding, but this is beyond the scope of the book. We'll assume that you are running on the desktop directly and that you have an account with enough access to install software. We will use `sudo` to do this.

To install Signet on Linux, follow the instructions at [apt.signetwallet.org](https://apt.signetwallet.org). We will add the APT repository to our system and then install the packages from it. Open the Terminal application and type the commands below. On a Debian Linux installation, the terminal application can be found in different places depending on the desktop environment. For example, on Xfce it can be found in the applications menu. Sometimes it can be found in the dock at the bottom of the screen. It's the icon with the symbols `>_`.

![](110/TerminalLinux.png)

In the commands, `$` is the command prompt and the backslash shows a split line. We assume that you will use `sudo`. If it is not installed, you will need to install it as root:

```
$ su -
Password: (enter the root password)
# apt update
# apt install -y sudo
# usermod -aG sudo <yourusername>
# exit
```

Then log out and in again on the machine.

To install Signet:

1. Import the signing key for the APT repository:

```
$ sudo apt update
$ sudo apt install -y curl gpg
$ sudo install -d -m 0755 /etc/apt/keyrings
$ curl -fsSL "https://apt.signetwallet.org/keys/signet.asc" | \
    sudo gpg --dearmor -o /etc/apt/keyrings/signet.gpg
$ sudo chmod 0644 /etc/apt/keyrings/signet.gpg
```

If you are worried about the validity of the GPG key, you can verify it. The long hexadecimal number beginning `867D` should match the one below.

```
$ gpg --show-keys /etc/apt/keyrings/signet.gpg
pub   ed25519 2026-11-06 [SC] [expires: 2030-11-06]
      867D46AE151D860DCA62F18739AF78B567D9A004
uid           Signet Wallet <key@signetwallet.org>
sub   cv25519 2026-11-06 [E] [expires: 2030-11-06]
```

2. Add the Debian Linux 13 repository:

```
$ echo "deb [signed-by=/etc/apt/keyrings/signet.gpg] https://apt.signetwallet.org/debian trixie main" \
    | sudo tee /etc/apt/sources.list.d/signet.list
```

3. Update the catalogue, install Signet and all its dependencies:

```
$ sudo apt update
$ sudo apt install -y signet-gtk
```

You can then run Signet. It depends on your desktop environment but on most of them you can run an application by pressing `ALT+F2`. For example, press `ALT+F2` and type `signet-gtk` to run Signet. Some desktop environments have an application menu or launcher in which you can search for Signet and then run it.

![](110/ApplicationFinder.png)

You can also run Signet from the command line (but it is quite verbose with its logging):

```
$ signet-gtk
```

{id: ID110-starting_2_Running}
## Running Signet for the First Time

Throughout the rest of the book, we will be using the Mac version of Signet. The screens are very similar on the Windows and Linux versions.

When you run Signet for the first time, you'll be presented with a disclaimer. Signet is very new software and you should be aware of this. It has not been audited by humans, but it has been code reviewed by AI. Also you need to take responsibility for protecting your keys. We will cover this later in the book. The disclaimer can be turned off in the Settings.

![](110/Disclaimer.png)

Next you will be given some options to set up an account for use on the Tezos network. Many wallets start from cold and assume you'll want to create a new account. When we designed Signet, we assumed that you might have a Tezos wallet already. If you have not used Tezos before, you'll need to `Create a new account`.

![](110/coldstart.png)

To create a new account, click the option on the menu and you'll move to a dialogue to create a key pair. What you are doing is creating a public-private cryptographic key pair - a public key and a secret key - suitable for use on a blockchain. This option will generate a new key pair which will allow you to use the Tezos blockchain. You can use the `tz1` key type for now - we'll cover the other types in a later chapter. Simply choose a name for your account ("My Account" is the default) and supply a password. Confirm the password by entering it again and then click `Create`. The password encrypts the keys on disk making it harder for someone to steal them. If this is your first time using a blockchain and cryptocurrency, welcome. You now have a key pair and an address ready to receive funds.

![](110/create.png)

The key you have made is generated on your machine and stored there too. We haven't introduced it to the network yet. Later we will fund the account, either from an exchange on *Mainnet* or from a *faucet* on a test network. When we start to do things on the blockchain, we will *reveal* our public key to it. At no point will our secret key be stored on the blockchain.

The name "My Account" is local and is your alias for the account. No-one else will know this name, unless you tell them of course. It isn't stored on the blockchain.

There are five other options to start with Signet. We will touch on them briefly now, but will cover them in more detail later on. If you have used Tezos before, you can import an existing account. The `Import an existing account` option allows you to bring your keys from another wallet. First you'll need to export the secret key from the wallet, then paste it into the dialogue below. You choose a name for it and optionally encrypt it with a password. If the key was protected with a password, you'll be asked for it when you import it.

![](110/secret.png)

Alternatively if you have a recovery phrase, you can use the Recovery phrase tab and import your key there.

![](110/recovery.png)

If your key is already set up on a Ledger with the Tezos Wallet application installed, you can use the key with Signet. Plug the Ledger in and run the Tezos Wallet application, then use the `Connect a Ledger` option. You can also connect to a remote signer but this is an advanced topic and we don't cover it in detail in this book.

If you have a QR code representing your account, you can use the `Import from QR code` method to restore your key. Signet can print a recovery sheet of your account details and you can use this to restore the account. This option can also be used to add other people's addresses to Signet or pair with the [Airgap Vault](https://airgap.it) key-store.

Finally, if you happen to have used the command-line wallet `octez-client`, Signet will detect its wallet directory and offer you the option to import it. This option does not appear if the directory is not detected. As it happens, Signet's wallet directory is compatible with `octez-client`'s.

{id: ID110-starting_2_Key}
## Key Hygiene

If you lose your keys, you lose your funds. If someone gets your keys, they have your funds. There are two rules for beginners:

1\. Before you do anything, back up your account keys.

On the production network *Mainnet*, your tez coins are valuable. Back up your keys regularly. You may think: "Whatever, I'll do it later". No, please do it now. This is easy in Signet. On the burger menu, choose `Export secret key...`.

![](110/export.png)

As a beginner, the best way to back up your key is to use the `Recovery Sheet...` button and print two copies. Store the copies in different offline places, such as a safe and a vault. We will go into more detail on key storage later on. But please do this step before you do anything involving real-world value.

2\. Don't get too attached to your account.

There's a temptation to treat your crypto account like a bank account. Your main bank account details probably haven't changed for years. Don't get too attached to your crypto address. You can make a new one very easily. With your first account, use it to try things out and test things. Once someone knows that this account is yours, they will know forever and they will be able to see all your transactions on the chain and know they are yours. When you've done a bit of experimenting, it might be worth generating some keys for different purposes. Perhaps you want to buy some NFTs and show your collection? Well, why not have a separate key for that?

{id: ID110-starting_2_Navigating}
## Navigating around Signet

The main screen of Signet has four buttons, a burger menu and information about your account. At the top is your account alias (in this case `My Account`) and a shortened Tezos address beginning `tz1`. You can copy the address by clicking the icon next to it. This is the address that will be used on the chain. The account alias is your name for the address and it is only known by your wallet software. It's a way for you to label your account. The account picture comes from your account's picture on the TzKT explorer.

By dropping down next to `My Account`, you can switch between accounts if you have more than one.

On the right is the network name *Mainnet*. This is the production Tezos network. You can drop this down and switch to another network, usually a test network. We'll cover networks in a section below. Below these are four buttons: `Send`, `Receive`, `Buy` and `Stake`. `Send` is for sending tez coins to other accounts. `Receive` is to get details about your Tezos address so that others can send coins to you. `Buy` takes you to a menu to buy tez from a provider. `Stake` is for delegation and staking, and we will cover these much later.

![](110/main.png)

On the Mac version, the burger menu on the top-right can also be found in the menu bar. It's called Operations.

Before we cover the message in the middle, the three tabs in the second half of the window show information about the account. Recent transactions will show your transactions including sends, receives and calls to smart contracts. Assets will show your DeFi assets and NFTs will show the NFTs that you have purchased.

At the very bottom is the name of the network node we are using to connect to the Tezos network. The green indicator says it is healthy.

The message "Key not found on chain" is there because we have not received any tez on *Mainnet* yet. Before we go and get some tez, let's look at a more interesting account. This is Captain Stake's account. He has some transactions:

![](110/recenttx.png)

Some DeFi assets:

![](110/assets.png)

And some NFTs. These are artworks purchased from various NFT sites. We will purchase some artwork in the later chapter [Decentralised Apps](#ID170-dapps_1_Distribute).

![](110/nfts.png)

You can see the same screens. Go to the little burger menu top-right and choose `Add address...` and paste in:

```
tz1dCaMnnMJk76UodjewCK67ABiXWjcKj73N
```

This should resolve as Captain Stake. Signet looks up addresses on the block explorer and suggests names for them for your address book. You'll then be able to see the same screens as above by switching to the account. Note that this is just an address book entry - you have his public key hash but you don't have his secret key.

{id: ID110-starting_2_Getting}
## Getting Your First tez

In the first days of cryptocurrencies, you would have to find someone else who had some and persuade them to give you some, usually for cash. Things are different now. There are *centralised exchanges* (CEX) offering cryptocurrencies in exchange for money (or *fiat currency*). Two examples are [Coinbase](https://coinbase.com/) and [Kraken](https://kraken.com/). There are also brokers and on-ramp services such as [Mt Pelerin](https://www.mtpelerin.com/). There are some things to be aware of:

1. Buying tez or any crypto-asset for the first time might require significant patience on your part.
2. In your country, there may be laws around purchasing cryptocurrencies. I'm afraid it's up to you to find out what is possible where you live.
3. You will have to provide details about yourself when you buy cryptocurrency. It is increasingly difficult to buy cryptocurrencies anonymously.
4. There may be some waiting times between signing up to a centralised exchange and being able to trade. There may even be waiting times between purchasing and receiving the coins.

For example, UK rules require a cooling-off period of at least 24 hours before a new consumer can be shown a direct-offer crypto-asset financial promotion. Such exchanges are required to show a disclaimer such as [this one](https://www.kraken.com/legal/uk/disclaimer):

![](110/kraken.png)

Make sure you read and understand the disclaimer. The key thing is that the UK government wants its citizens to understand that there are risks involved in crypto investments and that there is no central bank to help with mistakes. Similarly cryptoassets are not protected in the UK in the same way that some savings accounts are.

Additionally, some providers have further delay periods before sending you your cryptocurrency. When I first used Mt Pelerin, it took seven days to receive my tez. It depends on where you live and how much information you provide about yourself. But you will need some patience at the beginning of your crypto journey.

To get tez in your new Signet account, you can use the `Buy` button. Click the button and you will be presented with some options:

![](110/buy.png)

The provider is selectable and so is the currency. In my case I'm using British pounds sterling (GBP) and Mt Pelerin. Clicking `Continue` takes us to a dialogue where we can choose how much tez we want to buy. Clicking `Buy` takes us to an account signup process. If you are sure you want to buy tez, you can follow this process and use your credit card to get some tez.

If you'd rather not use the widget, you can click the `Open in browser instead` button and use your web browser.

![](110/mtpellerin.png)

Mt Pelerin is the only provider that is directly integrated into Signet. Unfortunately they don't serve every country in the world and the USA is one country that is not served. You can pick from three others in Signet: Coinbase, Kraken and Transak, but the providers are not integrated. Let's see what happens if we choose Coinbase:

![](110/coinbase.png)

Here we get a page with our address details, instructions and a button to click. The button will take us to the Coinbase website. You'll have to sign up there, buy the tez and transfer it to your Signet account.

Now I could improve this piece of Signet and in fact Transak will allow wallets to embed it, as will other providers. But that requires some extra work and developer API access. This may come later on depending on demand for the feature.

Please make sure that you record all your crypto-asset purchases - when you bought them and what you paid for them. You will need this detail for your tax filings, particularly if you sell them later.

{id: ID110-starting_2_Using}
## Using a Test Network

We covered test networks in the introduction. If you want to try something out without worrying about losing money, you can try it on one of the test networks. You can switch Signet between networks easily by choosing the network in the selector at the top right of the window:

![](120/networks.png)

{id: ID110-starting_2_Getting_2}
## Getting tez on a Test Network

If you don't want to spend any money at this stage, you can always use a test network. When you switch to a test network in Signet, the `Buy` button becomes a `Get` button. A test network usually has a *faucet* that gives out tez to participants. As the tez don't have real-world value, this is possible. Signet is integrated with the faucets on the test networks.

![](110/faucet.png)

The best test network to try things on for a beginner is *Shadownet*. Change to *Shadownet* by clicking on *Mainnet* and choosing *Shadownet* from the drop-down. The `Buy` button will now be a `Get` button. Click it, choose an amount of tez and click `Request` to get the tez. It takes a little while because there is a "proof-of-work challenge" to do to stop people draining the faucet of funds. Signet takes care of this for you. You can request more funds or click `Done` when you have finished.

After a minute or two, you will have some tez in your account.

![](110/funds.png)

Now that you have some tez coins, you can truly use the Tezos blockchain. You can work through the book on *Shadownet*, or with care on *Mainnet*. Remember that there is no central body to help you if you make a mistake, so double-check everything before you make a transaction. Measure twice, cut once.

{id: ID110-starting_2_Keeping}
## Keeping Up to Date

On the Mac and Windows platforms, Signet can check for updates and download them. On the Mac, go to the Signet menu and choose `Check for Updates...`. On Windows, you'll find it on the burger menu.

On Debian Linux, you can keep up to date as with any software installed with APT. This will update your system packages as well:

```
$ sudo apt update
$ sudo apt upgrade -y
```
