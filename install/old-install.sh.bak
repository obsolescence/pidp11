#!/bin/bash
#
#
# install script for PiDP-11
# v20241127
#
#PATH=/usr/sbin:/usr/bin:/sbin:/bin


# check this script is NOT run as root
if [ "$(whoami)" = "root" ]; then
    echo script must NOT be run as root
    exit 1
fi

if [ ! -d "/opt/pidp11" ]; then
    echo clone git repo into /opt/
    exit 1
fi

# system architecture (arm64 / amd64)
case "$(uname -m)" in
    aarch64) ARCH=arm64 ;;
    x86_64) ARCH=amd64 ;;
    *) ARCH=$(dpkg-architecture --query DEB_HOST_ARCH 2>/dev/null) ;;
esac

echo
echo
echo PiDP-11 install script
echo ======================
echo
echo The script can be re-run at any time to change things. Re-running the install
echo script and answering \'n\' to questions will leave those things unchanged.
echo You can recompile from source, but it is easier to just install the precompiled
echo binaries. 
echo
echo Too Long, Didn\'t Read?
echo Just say Yes to everything.
echo
echo


# Set required access privileges to pidp11 simulator
# =============================================================================

while true; do
    echo
    read -p "Set required access privileges to pidp11 simulator? " yn
    case $yn in
        [Yy]* )
            # make sure that the directory does not have root ownership
            # (in case the user did a simple git clone instead of 
            #  sudo -u pi git clone...)
            myusername=$(whoami)
            mygroup=$(id -g -n)
            sudo chown -R $myusername:$mygroup /opt/pidp11
            # make sure the user can access the GPIO (PiDP-11 front panel)
            if getent group gpio >/dev/null; then
                if ! id -nG "$myusername" | grep -qw gpio; then
                    sudo usermod -aG gpio "$myusername"
                    echo "Added $myusername to the gpio group - log out and in (or reboot) for it to take effect."
                fi
            fi
            # pidp11br file capabilities are applied after the binary is installed below
	    echo Done.
	    break
            ;;
        [Nn]* ) 
            echo Skipped the setting of access privileges.
	    break
            ;;
        * ) echo "Please answer yes or no.";;
    esac
done

# Install required dependencies
# =============================================================================
while true; do
    echo
    read -p "Install the required dependencies? " prxn
    case $prxn in
        [Yy]* ) 
            sudo apt update
            # build tools and the optional libs used by pidp11br:
            # SDL2 (graphics terminals), pcap (networking), readline/editline,
            # pcre2, png, vdeplug, and screen for the detached console
            sudo apt install -y build-essential libsdl2-dev libpcap-dev \
                libreadline-dev libedit-dev libpcre2-dev libpng-dev \
                libvdeplug-dev libcap2-bin screen
            # libgpiolib is only available on Raspberry Pi OS
            if [ -x /usr/bin/raspi-config ]; then
                sudo apt install -y libgpiolib-dev
            fi
            break
	    ;;
        [Nn]* ) 
            echo Skipped install of dependencies - OK if installed already
            break
	    ;;
        * ) echo "Please answer Y or N.";;
    esac
done

# Configure pidp11br capabilities (real-time panel thread, PCAP networking)

echo
read -p "Configure network and real-time permissions for pidp11br? " prxn
case $prxn in
    [Yy]* ) 
	    if [ -f /opt/pidp11/src/11_monolith/BIN/pidp11br ]; then
		sudo setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep /opt/pidp11/src/11_monolith/BIN/pidp11br
	    fi
	    ;;
    [Nn]* ) 
	    echo Skipped setting pidp11br permissions - OK if already set, otherwise the front panel thread and Ethernet will not work
	    break
	    ;;
	* ) echo "Please answer Y or N.";;
esac


# Deal with user choice of precompiled 64/32 bit or compile from src
# =============================================================================
pidpath=/opt/pidp11

while true; do
    echo
    read -p "(Y) to install precompiled binaries, or (C)ompile from source, or (S)kip? " prxn
    case $prxn in
        [Yy]* ) 
            echo
            if [ "$ARCH" = "arm64" ]; then
                subdir=backup64bit-binaries
                echo "This Raspberry Pi is running a 64-bit operating system."
            elif [ "$ARCH" = "amd64" ]; then
                subdir=backupAmd64-binaries
                echo "This is an amd64 Linux system, not a Raspberry Pi - OK, installing."
            else
                echo "No precompiled pidp11br for architecture $ARCH."
                echo "Please choose (C)ompile from source instead."
                continue
            fi
            echo
            echo Copying binaries from /opt/pidp11/bin/$subdir
            sudo mkdir -p $pidpath/src/11_monolith/BIN
            sudo cp $pidpath/bin/$subdir/pidp11br $pidpath/src/11_monolith/BIN/pidp11br
            sudo chmod 755 $pidpath/src/11_monolith/BIN/pidp11br
            for f in vt52 sty tek4010; do
                if [ -f $pidpath/bin/$subdir/$f ]; then
                    sudo cp $pidpath/bin/$subdir/$f $pidpath/bin/$f
                fi
            done
            # to run the RT panel thread, and for PCAP network access without sudo:
            sudo setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep $pidpath/src/11_monolith/BIN/pidp11br
            echo 
            echo Copied precompiled binaries into place.
            break
	    ;;
        [Cc]* ) 
            sudo mkdir -p $pidpath/src/11_monolith/BIN
            sudo rm -f $pidpath/src/11_monolith/BIN/pidp11br
            sudo $pidpath/src/makemonolith.sh
            sudo setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep $pidpath/src/11_monolith/BIN/pidp11br
            echo
            echo recompiled pidp11br from source.
            break
	    ;;
        [Ss]* ) 
            echo Skipped putting new binaries in place, things left untouched. 
            echo Rerun install if PiDP-11 does not work!
            break
	    ;;
        * ) echo "Please answer Y, C, or S.";;
    esac
done


# Install the pidp11 software
# =============================================================================
while true; do
    echo
    read -p "Install PiDP-11 package into OS? " prxn
    case $prxn in
        [Yy]* ) 
            # setup 'pdp.sh' (script to return to screen with pidp11) 
            # in home directory if it is not there yet
            test ! -L /home/pi/pdp.sh && ln -s /opt/pidp11/etc/pdp.sh /home/pi/pdp.sh
            # easier to use - just put a pdp11 command into /usr/local
            sudo ln -f -s /opt/pidp11/etc/pdp.sh /usr/local/bin/pdp11
            # the pdp11control script into /usr/local:
            sudo ln -f -s /opt/pidp11/bin/pdp11control.sh /usr/local/bin/pdp11control

            if [ "$ARCH" = "amd64" ]; then
                echo skipping autostart, because this is not a Raspberry Pi
                echo Not a problem: start manually by typing 
                echo pdp11control start x
                echo ...where x is the OS number normally set on the front panel.
                echo 
                echo Access the PDP-11 terminal by typing pdp11 afterwards.
                echo
                echo "But that is all in the manual..."
                echo
            else
                echo
                echo
                echo "Autostart the PDP-11 using the GUI(Y) or .profile (H)?"
                    read -p "-- Y recommended, H is for headless Pis without GUI:" yhn
                case $yhn in
                      [Yy]* ) 
                        mkdir -p ~/.config/autostart
                        cp /opt/pidp11/install/pdp11startup.desktop ~/.config/autostart
			echo
			echo Autostart via .desktop file for GUI setup
                        break
			;;
                      [NnHh]* ) 
                        # add pdp11 to the end of pi's .profile to let a new login 
                        # grab the terminal automatically
                        #   first, make backup .foo copy...
                        test ! -f /home/pi/profile.foo && cp -p /home/pi/.profile /home/pi/profile.foo
                        #   add the line to .profile if not there yet
                        if grep -xq "pdp11 # autostart" /home/pi/.profile
                        then
                            echo .profile already contains pdp11 for autostart, OK.
                        else
                            sed -e "\$apdp11 # autostart" -i /home/pi/.profile
                        fi
			echo
			echo autostart via .profile for headless use without GUI
                        break
			;;
                      * ) echo "Please answer Y or N.";;
                    esac
            fi
            break
	    ;;
        [Nn]* ) 
            echo Skipped software install
            break
	    ;;
        * ) echo "Please answer Y or N.";;
    esac
done


# 20231218 - install all operating systems, if desired
# =============================================================================
while true; do
    echo
    read -p "Download and install the PDP-11 operating systems? " prxn
    case $prxn in
        [Yy]* ) 
            cd /opt/pidp11
            wget -O /opt/pidp11/systems.tar.gz http://obsolescence.dev/pidp11/systems.tar.gz
            echo "Decompressing... (might take a while)"
            gzip -d systems.tar.gz
            tar -xvf systems.tar
            # fix known quirks in the current tarball's selections file:
            # 0101 calls the directory unixv1 but it is unix1; 1000 nkrvs has no directory
            if [ -f /opt/pidp11/systems/selections ]; then
                sed -i 's/^0101[[:space:]]\+unixv1/0101\tunix1/' /opt/pidp11/systems/selections
                sed -i '/^1000[[:space:]]\+nkrvs/d' /opt/pidp11/systems/selections
            fi
            break
	    ;;
        [Nn]* ) 
            echo PDP-11 operating systems not added at your request. You can do it later.
            break
	    ;;
        * ) echo "Please answer Y or N.";;
    esac
done


# 20241126 Add VT52 desktop icon
# =============================================================================
while true; do
    echo
    read -p "Add VT-52 desktop icon and desktop settings? " prxn
    case $prxn in
        [Yy]* ) 
            cp /opt/pidp11/install/vt52.desktop /home/pi/Desktop/
            cp /opt/pidp11/install/vt52fullscreen.desktop /home/pi/Desktop/
            cp /opt/pidp11/install/tty.desktop /home/pi/Desktop/
            cp /opt/pidp11/install/tek.desktop /home/pi/Desktop/
            cp /opt/pidp11/install/pdp11control.desktop /home/pi/Desktop/

            #make pcmanf run on double click, change its config file
            config_file="/home/pi/.config/libfm/libfm.conf"
            # Create the directory if it doesn't exist
            mkdir -p "$(dirname "$config_file")"
            # Add or update the quick_exec setting
            if grep -q "^\s*quick_exec=" "$config_file" 2>/dev/null; then
                echo ...Update existing setting...
                sed -i 's/^\s*quick_exec=.*/quick_exec=1/' "$config_file"
            else
                echo ...Adding the config file, it does not exist yet
                echo -e "[config]\nquick_exec=1" >> "$config_file"
            fi
        
            # wallpaper
            # When run over ssh there is no graphical session environment.
            # Borrow the local desktop's: pcmanfm runs on XWayland (:0) as
            # the same user, so these variables let it reach the live desktop.
            if [ -z "$DISPLAY" ] && [ -z "$WAYLAND_DISPLAY" ]; then
                export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
                export XAUTHORITY="$HOME/.Xauthority"
                export DISPLAY=:0
            fi
            if ! pcmanfm --set-wallpaper /opt/pidp11/install/wallpaper.jpeg --wallpaper-mode=fit; then
                echo "No active desktop session - wallpaper skipped; re-run this install from the desktop later to apply it."
            fi

            echo
            echo "Installing Teletype font..."
            echo
            mkdir -p ~/.fonts
                cp /opt/pidp11/install/TTY33MAlc-Book.ttf ~/.fonts/
            fc-cache -v -f


            echo "Desktop updated."
            break
	    ;;

        [Nn]* ) 
            echo Skipped. You can do it later by re-running this install script.
            break
	    ;;
        * ) echo "Please answer Y or N.";;
    esac
done
echo



# 20241126 Add Chase Covello's updated 2.11BSD straight from his github
# =============================================================================
while true; do
    echo
    read -p "2024 update: Add Chase Covello's updated 2.11BSD ? " prxn
    case $prxn in
        [Yy]* ) 
            # Directory path
            dir="/opt/pidp11/systems/211bsd+"
            echo
            echo "Checking if xz-utils is installed for decompression:"
            sudo apt install xz-utils

            # Check if the directory for Chase Covello's 211BSD already exists
            if [ -d "$dir" ]; then
                echo
		echo "You already have the 211BSD+ directory!"
                echo "boot.ini and the disk image in $dir will be updated."
            else
                echo
                echo "Creating $dir..."
                mkdir "$dir"
                echo
            fi
            echo
            echo "Downloading from github.com/chasecovello/211bsd-pidp11"
            echo "please visit that page for more information"
            echo
            # --no-check-certificate because of unclear Encryption errors from github
            curl -L -o "${dir}/boot.ini" \
            "https://raw.githubusercontent.com/chasecovello/211bsd-pidp11/refs/heads/master/boot.ini" 
            curl -L -o "${dir}/2.11BSD_rq.dsk.xz" \
            "https://github.com/chasecovello/211bsd-pidp11/raw/refs/heads/master/2.11BSD_rq.dsk.xz"
            echo
            echo Decompressing...
            cd "${dir}"
            unxz -f ./2.11BSD_rq.dsk.xz
            echo
            echo Modifying boot.ini by commenting out the icr device for bmp280 i2c
            sed -i 's/^attach icr icr.txt$/;attach icr icr.txt/' "${dir}/boot.ini"
            echo Modifying boot.ini by enabling the line set realcons connected:
            sed -i 's/^;set realcons connected$/set realcons connected/' "${dir}/boot.ini"
            echo
            echo ...Done.

            # Insert a new entry for the OS in the boot options selections file
            file="/opt/pidp11/systems/selections"
            new_line="0211"$'\t'"211bsd+"
            echo
            # Check if the file exists, create it if it doesn't
            if [ ! -f "$file" ]; then
                echo "$file does not exist. That's fatal - check your /opt/pidp11 directory..."
                exit 1
            fi

            # Add the new line to selections and sort it alphabetically
            echo "...Adding boot option $new_line to selections menu"
            sh -c "{ cat \"$file\"; echo \"$new_line\"; } | sort | uniq > temp_file && mv temp_file \"$file\""

            echo ...Done. 
	    echo
	    echo Reboot with SR switches set to 0211 to boot the new system.
            echo Do not forget to visit github.com/chasecovello/211bsd-pidp11 
            echo to find out about all the good stuff on this update!
            echo
            break
	    ;;

        [Nn]* ) 
            echo Skipped. You can do it later by re-running this install script.
            break
	    ;;
        * ) echo "Please answer Y or N.";;
    esac
done
echo


# 20241126 Add Johnny Billquist's latest RSX-11MPlus with BQTC/IP
# =============================================================================
while true; do
    echo
    read -p "2024: Add Johnny Billquist's latest RSX-11MPlus with BQTC/IP? " prxn
    case $prxn in
        [Yy]* ) 
            # Directory path
            dir="/opt/pidp11/systems/rsx11bq"
            # Check if the directory for Johnny Billquists RSX-11 already exists
            if [ -d "$dir" ]; then
                echo "You already have the Billquist RSX11BQ directory!"
                echo "Only the disk image in $dir will be updated."
            else
                echo
                echo "Creating $dir..."
                mkdir "$dir"
                echo
                echo "Copying boot.ini from install/boot.ini.bilquist directory..."
                cp /opt/pidp11/install/boot.ini.bilquist "${dir}/boot.ini"
            fi

            echo
            echo "Getting files from ftp://ftp.dfupdate.se/pub/pdp11/rsx/pidp/"
            echo
            echo "Files will be downloaded by anonymous ftp from dfupdate.se."
            echo "As a courtesy, leave your email address (that is ftp etiquette)"
            echo
            read -p "Enter your email address: " email
            ftp_url="ftp://ftp.dfupdate.se/pub/pdp11/rsx/pidp"
            files=("pidp.dsk.gz" "pidp.tap.gz")
            cd ${dir}
            rsx_download_ok=1
            for file in "${files[@]}"; do
                echo
                echo "Downloading $file..."
                if ! wget --tries=1 --connect-timeout=20 --read-timeout=60 \
                        --user="anonymous" --password="$email" -O ${file} "${ftp_url}/${file}" \
                        || [ ! -s "${file}" ]; then
                    rm -f "${file}"
                    rsx_download_ok=0
                    break
                fi
                echo
                echo Decompressing...
                echo
                if ! gunzip -f "${file}"; then
                    rm -f "${file%.gz}" "${file}"
                    rsx_download_ok=0
                    break
                fi
            done
            if [ "$rsx_download_ok" -ne 1 ]; then
                echo
                echo "dfupdate FTP server seems down. Try again later and if it persists, please let us know on the PiDP-11 Google Group?"
                echo "Skipping Johnny Billquist's RSX-11MPlus for now - you can rerun this install script later."
                echo
                break
            fi

            echo
            # Insert a new line for the OS in the boot options selections file
            file="/opt/pidp11/systems/selections"
            new_line="2024"$'\t'"rsx11bq"
            echo
            echo
            # Check if the selections file exists
            if [ ! -f "$file" ]; then
                echo "$file does not exist. That's fatal - check your /opt/pidp11 directory..."
                exit 1
            fi

            # Add the new line to selections and sort it alphabetically
            echo "...Adding boot option $new_line to selections menu"
            sh -c "{ cat \"$file\"; echo \"$new_line\"; } | sort | uniq > temp_file && mv temp_file \"$file\""

            echo Done. Set SR switches to octal 2024 to boot this newly installed RSX.
            echo    Do not forget to visit http://mim.stupi.net/pidp.htm 
            echo    to find out about all the good stuff in this update!
            echo

            break
	    ;;

        [Nn]* ) 
            echo Skipped. You can do it later by re-running this install script.
            break
	    ;;
        * ) echo "Please answer Y or N.";;
    esac
done
echo
echo Done. Please do a sudo reboot and the front panel will come to life.
echo Rerun this script if you want to do any install modifications.

