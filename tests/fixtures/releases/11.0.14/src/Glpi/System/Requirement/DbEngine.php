<?php
// Relevant switch from glpi-project/glpi tag 11.0.14, GPL-3.0-or-later.
// https://github.com/glpi-project/glpi/blob/11.0.14/src/Glpi/System/Requirement/DbEngine.php
switch ($server) {
    case 'MariaDB':
        $min_version = '10.6';
        break;
    case 'MySQL':
    default:
        $min_version = '8.0';
        break;
}
